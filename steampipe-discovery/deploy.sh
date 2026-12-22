#!/bin/bash
# Plant the exposures this lab looks for. Takes about three minutes.
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-west-2
cd "$(dirname "$0")"

# A year-old Amazon Linux 2023 image, so the patch scan has something to report.
year_ago=$(date -u -d '1 year ago' +%Y-%m 2>/dev/null || date -u -v-1y +%Y-%m)
image=$(aws ec2 describe-images --owners amazon --include-deprecated \
    --filters "Name=name,Values=al2023-ami-2023.*-kernel-6.1-arm64" "Name=creation-date,Values=${year_ago}*" \
    --query 'sort_by(Images, &CreationDate)[0].ImageId' --output text)
if [[ -z "$image" || "$image" == "None" ]]; then
    echo "No Amazon Linux 2023 image from $year_ago was found. Using the newest one instead."
    image=$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64 \
        --query Parameter.Value --output text)
fi

aws cloudformation deploy --stack-name steampipe-discovery --template-file seed-stack.yaml \
    --capabilities CAPABILITY_NAMED_IAM --no-fail-on-empty-changeset \
    --parameter-overrides "ServerImage=$image" "$@"

# Check the server against the default patch baseline. Scan only: it installs nothing.
server=$(aws cloudformation describe-stacks --stack-name steampipe-discovery \
    --query "Stacks[0].Outputs[?OutputKey=='ServerId'].OutputValue" --output text)
echo "Waiting for the server to check in with Systems Manager..."
until [[ $(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$server" \
    --query 'InstanceInformationList[0].PingStatus' --output text) == Online ]]; do sleep 10; done
aws ssm send-command --instance-ids "$server" --document-name AWS-RunPatchBaseline \
    --parameters Operation=Scan --comment "steampipe-discovery lab: patch scan" --query Command.CommandId --output text >/dev/null
echo "Planted. The patch scan finishes in a few minutes: until then, 'servers' shows no patch counts."
