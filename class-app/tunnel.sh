#!/bin/bash
# Open a private tunnel from this machine to the app, through AWS Systems Manager (ECS Exec).
# The app has no public address and no inbound rules; this is the only way in.
#
#   ./tunnel.sh               http://localhost:8080 reaches the app until you press Ctrl-C
#   ./tunnel.sh 9000          the app on another local port
#   ./tunnel.sh grafana       http://localhost:3000 reaches Grafana (traces, logs, metrics)
#   ./tunnel.sh grafana 3001  Grafana on another local port
#
# Needs the Session Manager plugin for the AWS CLI (CloudShell has it; if not, this script installs it).
set -euo pipefail
cd "$(dirname "$0")"
source ./config.env
export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"
if [ "${1:-}" = "grafana" ]; then
  service="$APP_NAME-signals"; container=lgtm; remote_port=3000; local_port=${2:-3000}
else
  service="$APP_NAME"; container=app; remote_port=8080; local_port=${1:-8080}
fi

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

# A busy local port (an old tunnel, or another program) would make the tunnel fail with an unclear error.
if python3 -c "import socket,sys; s=socket.socket(); sys.exit(0 if s.connect_ex(('127.0.0.1', $local_port)) == 0 else 1)" 2>/dev/null; then
  echo "Port $local_port on this computer is already in use (an old tunnel still running, or another program)." >&2
  if [ "$service" = "$APP_NAME" ]; then hint="./tunnel.sh $((local_port + 1))"; else hint="./tunnel.sh grafana $((local_port + 1))"; fi
  echo "Close it, or pick another port: $hint" >&2
  exit 1
fi

task=$(aws ecs list-tasks --cluster "$APP_NAME" --service-name "$service" --desired-status RUNNING --query 'taskArns[0]' --output text)
[ "$task" != "None" ] || { echo "$service is not running. Run ./deploy.sh first." >&2; exit 1; }
task_id=${task##*/}
runtime_id=$(aws ecs describe-tasks --cluster "$APP_NAME" --tasks "$task" \
  --query "tasks[0].containers[?name=='$container'].runtimeId | [0]" --output text)

echo "Tunnel open: http://localhost:$local_port  (Ctrl-C to close)"
exec aws ssm start-session --target "ecs:${APP_NAME}_${task_id}_${runtime_id}" \
  --document-name AWS-StartPortForwardingSession \
  --parameters "{\"portNumber\":[\"$remote_port\"],\"localPortNumber\":[\"$local_port\"]}"
