#!/bin/bash
set -euo pipefail

name="${1:?Usage: mkpvc <name> [size]}"
size="${2:-1Gi}"

cat <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: $name
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: $size
EOF