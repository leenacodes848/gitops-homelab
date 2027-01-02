#!/bin/bash
# Restore a backup of linkding or mealie.
#   scripts/restore-backup linkding                 test only: download the latest backup and check it
#   scripts/restore-backup linkding --live          replace the app's database and uploads (stop the app first)
#   scripts/restore-backup linkding --live 1a2b3c4d  the same, from one specific backup
set -euo pipefail

app="${1:?Usage: restore-backup <linkding|mealie> [--live] [snapshot]}"
shift
live=false
if [ "${1:-}" = "--live" ]; then live=true; shift; fi
snapshot="${1:-latest}"

case "$app" in
  linkding) uid=33;  db=db.sqlite3 ;;
  mealie)   uid=911; db=mealie.db ;;
  *) echo "Unknown app: $app" >&2; exit 1 ;;
esac

if $live && [ -n "$(kubectl -n "$app" get pods -l app="$app" -o name)" ]; then
  echo "$app is still running. Stop it first (see the guide)." >&2
  exit 1
fi

# Use the same images as the backup job
image() { kubectl -n "$app" get cronjob "$app-backup" -o jsonpath="{.spec.jobTemplate.spec.template.spec.$1[0].image}"; }
app_image="$(image initContainers)"
restic_image="$(image containers)"
job="$app-restore-$(date +%s)"

kubectl apply -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: $job
  namespace: $app
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 86400
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext: { runAsNonRoot: true, runAsUser: $uid, runAsGroup: $uid, fsGroup: $uid, seccompProfile: { type: RuntimeDefault } }
      initContainers:
        - name: download
          image: $restic_image
          securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: ["ALL"] } }
          args: ["restore", "$snapshot", "--host", "$app", "--target", "/scratch"]
          env: [{ name: RESTIC_CACHE_DIR, value: /scratch/.cache }]
          envFrom: [{ secretRef: { name: $app-backup-secrets } }]
          volumeMounts: [{ name: scratch, mountPath: /scratch }]
      containers:
        - name: restore
          image: $app_image
          securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: ["ALL"] } }
          command:
            - python
            - -c
            - |
              import os, shutil, sqlite3, time
              src, dst, db = "/scratch/data", "/live", "$db"
              con = sqlite3.connect(f"{src}/{db}")
              check = con.execute("PRAGMA integrity_check").fetchone()[0]
              assert check == "ok", check
              tables = con.execute("select count(*) from sqlite_master where type='table'").fetchone()[0]
              con.close()
              print(f"backup is readable: {tables} tables,", sorted(os.listdir(src)))
              if "$live" == "true":
                  old = f"{dst}/.before-restore-{int(time.time())}"
                  os.mkdir(old)
                  # Set aside what the backup replaces, plus the live database's side files
                  for name in os.listdir(dst):
                      if name in os.listdir(src) or name.startswith(db):
                          shutil.move(f"{dst}/{name}", old)
                  for name in os.listdir(src):
                      copy = shutil.copytree if os.path.isdir(f"{src}/{name}") else shutil.copy2
                      copy(f"{src}/{name}", f"{dst}/{name}")
                  print("restored. The previous data is in", os.path.basename(old))
              else:
                  print("test only: the app's data was not changed")
          volumeMounts:
            - { name: scratch, mountPath: /scratch }
$(if $live; then echo "            - { name: data, mountPath: /live }"; fi)
      volumes:
        - name: scratch
          emptyDir: {}
$(if $live; then printf '        - name: data\n          persistentVolumeClaim: { claimName: %s-data }\n' "$app"; fi)
EOF

for _ in $(seq 120); do
  done_="$(kubectl -n "$app" get job "$job" -o jsonpath='{.status.succeeded}{.status.failed}')"
  [ -n "$done_" ] && break
  sleep 5
done
kubectl -n "$app" logs "job/$job" --all-containers
[ "$(kubectl -n "$app" get job "$job" -o jsonpath='{.status.succeeded}')" = "1" ]