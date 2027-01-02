#!/bin/bash
# Copy the newest audiobookshelf backup from R2 back into the app's backups folder.
# Then open Settings > Backups in audiobookshelf and press Restore on it.
set -euo pipefail

ns=audiobookshelf
job="audiobookshelf-restore-$(date +%s)"
image="$(kubectl -n $ns get cronjob audiobookshelf-backup \
  -o jsonpath='{.spec.jobTemplate.spec.template.spec.containers[0].image}')"

kubectl apply -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: $job
  namespace: $ns
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 86400
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext: { runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000, fsGroup: 1000, seccompProfile: { type: RuntimeDefault } }
      containers:
        - name: download
          image: $image
          securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: ["ALL"] } }
          args: ["restore", "latest", "--host", "audiobookshelf", "--target", "/metadata"]
          env: [{ name: RESTIC_CACHE_DIR, value: /scratch/.cache }]
          envFrom: [{ secretRef: { name: audiobookshelf-backup-secrets } }]
          volumeMounts:
            - { name: metadata, mountPath: /metadata }
            - { name: scratch, mountPath: /scratch }
      volumes:
        - name: metadata
          persistentVolumeClaim: { claimName: audiobookshelf-metadata }
        - name: scratch
          emptyDir: {}
EOF

kubectl -n $ns wait --for=condition=complete "job/$job" --timeout=10m
kubectl -n $ns rollout restart deploy/audiobookshelf # so the app notices the file