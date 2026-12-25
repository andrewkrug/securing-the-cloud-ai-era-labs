#!/bin/bash
# Open a private tunnel from this machine to the app, through AWS Systems Manager (ECS Exec).
# The app has no public address and no inbound rules; this is the only way in.
#
#   ./tunnel.sh            http://localhost:8080 reaches the app until you press Ctrl-C
#   ./tunnel.sh 9000       use another local port
#
# Needs the Session Manager plugin for the AWS CLI. In CloudShell this script offers to install it.
set -euo pipefail
cd "$(dirname "$0")"
source ./config.env
export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"
local_port=${1:-8080}

if ! command -v session-manager-plugin >/dev/null 2>&1; then
  if [ -n "${AWS_EXECUTION_ENV:-}" ] && [[ "${AWS_EXECUTION_ENV}" == CloudShell* ]] && [ "$(uname -m)" = x86_64 ]; then
    echo "Installing the Session Manager plugin (CloudShell) ..."
    curl -sSfL -o /tmp/session-manager-plugin.rpm \
      https://s3.amazonaws.com/session-manager-downloads/plugin/latest/linux_64bit/session-manager-plugin.rpm
    sudo dnf install -y -q /tmp/session-manager-plugin.rpm
  else
    echo "Install the Session Manager plugin first:" >&2
    echo "  https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html" >&2
    exit 1
  fi
fi

task=$(aws ecs list-tasks --cluster "$APP_NAME" --service-name "$APP_NAME" --desired-status RUNNING --query 'taskArns[0]' --output text)
[ "$task" != "None" ] || { echo "The app is not running. Run ./deploy.sh first." >&2; exit 1; }
task_id=${task##*/}
runtime_id=$(aws ecs describe-tasks --cluster "$APP_NAME" --tasks "$task" \
  --query "tasks[0].containers[?name=='app'].runtimeId | [0]" --output text)

echo "Tunnel open: http://localhost:$local_port  (Ctrl-C to close)"
exec aws ssm start-session --target "ecs:${APP_NAME}_${task_id}_${runtime_id}" \
  --document-name AWS-StartPortForwardingSession \
  --parameters "{\"portNumber\":[\"8080\"],\"localPortNumber\":[\"$local_port\"]}"
