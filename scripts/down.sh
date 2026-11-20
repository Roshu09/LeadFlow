#!/usr/bin/env bash
# Remove the local environment. The database volume goes with the cluster.
set -euo pipefail
cd "$(dirname "$0")/.."

# Platform first, while the cluster still exists; then the cluster itself.
terraform -chdir=infra/platform destroy -input=false -auto-approve \
  || echo "platform destroy failed (cluster already gone?), continuing"
terraform -chdir=infra/cluster destroy -input=false -auto-approve
