#!/usr/bin/env bash
# Create the local environment: the k3d cluster, then everything inside it.
# Safe to re-run.
set -euo pipefail
cd "$(dirname "$0")/.."

for stage in cluster platform; do
  echo "==> terraform apply: infra/$stage"
  terraform -chdir="infra/$stage" init -input=false
  terraform -chdir="infra/$stage" apply -input=false -auto-approve
done

echo "==> cluster state"
kubectl get nodes
kubectl -n leadflow get pods,pvc
