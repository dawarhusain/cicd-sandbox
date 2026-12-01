#!/usr/bin/env bash
# Destroys everything this project created in the sandbox, then lists anything left.
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
aws sts get-caller-identity --query Account --output text | grep -qx 868054944287 || { echo "not the sandbox account, abort"; exit 1; }
read -r -p "Destroy prod, dev and bootstrap in 868054944287? type yes: " ok
[ "$ok" = yes ] || exit 1
for e in prod dev; do
  (cd "infra/envs/$e" && terraform init -input=false >/dev/null && terraform destroy -input=false -auto-approve)
done
(cd infra/bootstrap && terraform destroy -input=false -auto-approve)
echo "--- still tagged project=cicd-sandbox (can lag a few minutes after delete):"
aws resourcegroupstaggingapi get-resources --tag-filters Key=project,Values=cicd-sandbox --query 'ResourceTagMappingList[].ResourceARN' --output text
echo "--- log groups left (Glue run logs are created by AWS, delete if listed):"
aws logs describe-log-groups --query 'logGroups[].logGroupName' --output text
