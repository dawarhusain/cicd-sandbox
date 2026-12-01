#!/usr/bin/env bash
# Destroys everything this project created in the sandbox, then lists anything left.
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
aws sts get-caller-identity --query Account --output text | grep -qx 868054944287 || { echo "not the sandbox account, abort"; exit 1; }
read -r -p "Destroy prod, dev and bootstrap in 868054944287? type yes: " ok
[ "$ok" = yes ] || exit 1
# Hand-made test resources (outside Terraform).
aws glue delete-job --job-name other_team_job >/dev/null 2>&1 || true
for e in prod dev; do
  (cd "infra/envs/$e" && terraform init -input=false >/dev/null && terraform destroy -input=false -auto-approve)
done
# After the env destroys: their jobs no longer reference the connection.
aws glue delete-connection --connection-name other_team_network >/dev/null 2>&1 || true
(cd infra/bootstrap && terraform destroy -input=false -auto-approve)
# Log groups AWS creates on its own when Glue jobs run.
for g in $(aws logs describe-log-groups --log-group-name-prefix /aws-glue/ --query 'logGroups[].logGroupName' --output text); do
  aws logs delete-log-group --log-group-name "$g"
done
echo "--- still tagged project=cicd-sandbox (can lag a few minutes after delete):"
aws resourcegroupstaggingapi get-resources --tag-filters Key=project,Values=cicd-sandbox --query 'ResourceTagMappingList[].ResourceARN' --output text
echo "--- log groups left (should be empty):"
aws logs describe-log-groups --query 'logGroups[].logGroupName' --output text
