#!/bin/bash
# Copy the logs into your account and set up Athena. Takes about two minutes.
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-west-2
cd "$(dirname "$0")"
aws cloudformation deploy --stack-name cloudtrail-athena --template-file athena-stack.yaml \
    --capabilities CAPABILITY_IAM --no-fail-on-empty-changeset "$@"
echo "Ready. Start with: ./query.sh overview"
