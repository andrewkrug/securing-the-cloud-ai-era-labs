#!/bin/bash
# Delete everything the lab planted, including the build user's access key and the server.
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-west-2
aws cloudformation delete-stack --stack-name steampipe-discovery
echo "Deleting. This takes about five minutes."
aws cloudformation wait stack-delete-complete --stack-name steampipe-discovery
echo "Done. Nothing from this lab is left in your account."
echo "To remove Steampipe as well: rm -rf /tmp/steampipe"
