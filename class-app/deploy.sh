#!/bin/bash
# Deploy the class app into the AWS account your credentials point at. One command:
#
#   ./deploy.sh            asks before it creates anything
#   ./deploy.sh -y         does not ask
#
# Needs: AWS CLI v2, Docker, Python 3. OpenTofu is downloaded into /tmp if it is missing.
# Works in AWS CloudShell. Settings come from config.env. OpenTofu's state is kept in an S3 bucket in
# this account (made here the first time), so you can run this again from a new CloudShell session, also
# after a run that was cut off.
#
# STARTING VERSION: INSECURE ON PURPOSE. Use a learning account only, never production.
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
source ./config.env
source ./bin/lib.sh

start=$(date +%s)
assume_yes=${1:-}

need aws
need docker
need python3
ensure_tofu

account=$(aws sts get-caller-identity --query Account --output text)
echo "Account: $account   Region: $AWS_REGION   App: $APP_NAME"
echo "Model:   $MODEL_NAME at $MODEL_BASE_URL (key source: $MODEL_KEY_SOURCE, path: $MODEL_PATH)"
if [ "$assume_yes" != "-y" ]; then
  read -r -p "Deploy into this account? Use a learning account only. [y/N] " answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ] || { echo "Stopped."; exit 1; }
fi

# --- The model key, kept out of OpenTofu's state ---
key_param="/$APP_NAME/model-api-key"
if [ "$MODEL_KEY_SOURCE" = "key" ]; then
  if aws ssm get-parameter --region "$AWS_REGION" --name "$key_param" --query Parameter.Name --output text >/dev/null 2>&1 && [ -z "${MODEL_API_KEY:-}" ]; then
    echo "Model key: already saved in SSM Parameter Store ($key_param)."
  else
    if [ -z "${MODEL_API_KEY:-}" ]; then
      read -r -s -p "Paste your model API key (not shown): " MODEL_API_KEY; echo
    fi
    [ -n "$MODEL_API_KEY" ] || { echo "No key given. Set MODEL_KEY_SOURCE=class-ai in config.env to use class AI." >&2; exit 1; }
    put_secret "$key_param" "$MODEL_API_KEY"
    unset MODEL_API_KEY
    echo "Model key: saved in SSM Parameter Store ($key_param)."
  fi
fi

# --- The app's own gateway key (MODEL_PATH=gateway or waf). The gateway keeps only its hash. ---
if [ "$MODEL_PATH" != "direct" ]; then
  gw_param="/$APP_NAME/gateway-app-key"
  if ! aws ssm get-parameter --region "$AWS_REGION" --name "$gw_param" --query Parameter.Name --output text >/dev/null 2>&1; then
    put_secret "$gw_param" "pwgw-$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
    echo "Gateway key for the app: made and saved in SSM Parameter Store ($gw_param)."
  fi
fi

# --- Infrastructure, pass 1: the image repository ---
tofu_init create
step "Creating the image repository"
tofu_apply -target=aws_ecr_repository.app -var image="" >/dev/null
repo=$(tf output -raw ecr_repository_url)

# --- The container image, built for this machine's processor so nothing is emulated ---
case "$(uname -m)" in
  x86_64|amd64) arch=X86_64; platform=linux/amd64 ;;
  arm64|aarch64) arch=ARM64; platform=linux/arm64 ;;
  *) echo "Unsupported processor: $(uname -m)" >&2; exit 1 ;;
esac
tag=$(app_image_tag)
image="$repo:$tag"
step "Building the app image ($platform, tag $tag; 1 to 3 minutes the first time)"
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "${repo%%/*}" >/dev/null
rm -rf app/data && cp -R data app/data
docker build --quiet --platform "$platform" -t "$image" app >/dev/null
rm -rf app/data
docker push --quiet "$image" >/dev/null

# --- Infrastructure, pass 2: everything else ---
step "Creating the network, practice servers, signals and app (about 4 minutes)"
if [ "$MODEL_PATH" != "waf" ]; then
  ./bin/waf.sh down   # switching away from waf: detach WAF before the load balancer goes
  # The gateway's security group lets the load balancer's group in. OpenTofu deletes the load balancer's
  # group before it updates the gateway's, and AWS refuses that (DependencyViolation) for 15 minutes
  # before the deploy fails, so take that one rule out first.
  sg_id() { aws ec2 describe-security-groups --region "$AWS_REGION" --filters Name=group-name,Values="$1" \
              --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null; }
  alb_sg=$(sg_id "$APP_NAME-alb"); gw_sg=$(sg_id "$APP_NAME-gateway")
  if [ "${alb_sg:-None}" != None ] && [ "${gw_sg:-None}" != None ]; then
    aws ec2 revoke-security-group-ingress --region "$AWS_REGION" --group-id "$gw_sg" \
      --ip-permissions "IpProtocol=tcp,FromPort=4000,ToPort=4000,UserIdGroupPairs=[{GroupId=$alb_sg}]" >/dev/null 2>&1 || true
  fi
fi
tofu_apply -var image="$image" -var cpu_architecture="$arch"
if [ "$MODEL_PATH" = "waf" ]; then
  step "Attaching AWS WAF to the gateway's load balancer"
  ./bin/waf.sh up
fi

elapsed=$(( $(date +%s) - start ))
echo
echo "Deployed in $((elapsed / 60)) min $((elapsed % 60)) s."
echo
echo "Next:"
echo "  ./tunnel.sh                    open the private tunnel to the app (leave it running)"
echo "  ./bin/$APP_NAME servers        in another terminal: list the practice servers"
echo "  ./bin/$APP_NAME model-test     check that the model answers"
echo "  ./bin/$APP_NAME start --wait   collect, triage and plan, then wait for your approval"
echo "  http://localhost:8080          the web page for plans and approvals (through the tunnel)"
echo "  ./tunnel.sh grafana            traces, logs and metrics: http://localhost:3000 (ready about 3 minutes after deploy)"
