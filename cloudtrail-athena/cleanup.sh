#!/bin/bash
# Delete the lab stack. That also removes the logs, the tables and the query results.
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-west-2
aws cloudformation delete-stack --stack-name cloudtrail-athena
echo "Deleting. This takes about a minute."
aws cloudformation wait stack-delete-complete --stack-name cloudtrail-athena
echo "Done. Nothing from this lab is left in your account."
