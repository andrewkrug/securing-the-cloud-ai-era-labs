# Shared helpers for deploy.sh, destroy.sh and tunnel.sh. Source it after config.env.

TOFU_VERSION=1.12.5
# SHA-256 of the release zips, from tofu_1.12.5_SHA256SUMS on the v1.12.5 GitHub release. Pinned here,
# not downloaded next to the binary, so a tampered release can't also supply a matching checksum.
TOFU_SHA256_AMD64=dade9650e6b74fc7a8b986bd8717497d32f9e09cf82e479afef4977fa3085536
TOFU_SHA256_ARM64=528f4eea63452bbddb30fa4f1780b57fac8d7676f9dda0f772e847bb62c1260a

# Provider plugins are big. Keep them in /tmp, so CloudShell's 1 GB home folder stays free.
# The state file stays in infra/, so destroy.sh still works after a CloudShell restart.
export TF_DATA_DIR="${TMPDIR:-/tmp}/$APP_NAME-tofu"
export TF_IN_AUTOMATION=1
export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"
# In CloudShell, Docker's login token goes to /tmp, not unencrypted into the home folder.
if [[ "${AWS_EXECUTION_ENV:-}" == CloudShell* ]]; then
  export DOCKER_CONFIG="${TMPDIR:-/tmp}/$APP_NAME-docker"
  mkdir -p "$DOCKER_CONFIG" && chmod 700 "$DOCKER_CONFIG"
fi

step() { echo; echo "==> $*"; }

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing: $1. Install it, or use AWS CloudShell, which has it." >&2; exit 1; }
}

ensure_tofu() {
  if command -v tofu >/dev/null 2>&1; then TOFU=tofu; return; fi
  TOFU="${TMPDIR:-/tmp}/tofu-$TOFU_VERSION/tofu"
  [ -x "$TOFU" ] && return
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)  asset=linux_amd64; sum=$TOFU_SHA256_AMD64 ;;
    Linux-aarch64) asset=linux_arm64; sum=$TOFU_SHA256_ARM64 ;;
    *) echo "Install OpenTofu $TOFU_VERSION yourself: https://opentofu.org/docs/intro/install/" >&2; exit 1 ;;
  esac
  step "Downloading OpenTofu $TOFU_VERSION into ${TMPDIR:-/tmp}"
  zip="${TMPDIR:-/tmp}/tofu_${TOFU_VERSION}_${asset}.zip"
  curl -sSfL -o "$zip" "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_${asset}.zip"
  echo "${sum}  ${zip}" | sha256sum -c - >/dev/null
  mkdir -p "$(dirname "$TOFU")"
  (cd "$(dirname "$TOFU")" && python3 -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract('tofu')" "$zip")
  chmod +x "$TOFU"
  rm -f "$zip"
}

tf() { "$TOFU" -chdir="$HERE/infra" "$@"; }

# The app image's tag: a hash of the app's files and the saved data, so an unchanged app keeps its image.
app_image_tag() {
  (cd "$HERE/app" && find . -type f ! -path '*/__pycache__/*' ! -path './tests/*' ! -path './.venv/*' ! -path './.pytest_cache/*' -print0 | sort -z | xargs -0 sha256sum; sha256sum ../data/*.json) | sha256sum | cut -c1-12
}

tofu_init() {
  step "Preparing OpenTofu"
  tf init -input=false -no-color >/dev/null
}

# Every setting comes from config.env, so deploy and destroy always agree.
tofu_vars() {
  TOFU_VARS=(-var "app_name=$APP_NAME" -var "company_name=$COMPANY_NAME" -var "region=$AWS_REGION"
    -var "model_key_source=$MODEL_KEY_SOURCE" -var "model_base_url=$MODEL_BASE_URL" -var "model_name=$MODEL_NAME"
    -var "max_model_calls_per_day=$MAX_MODEL_CALLS_PER_DAY" -var "server_ami_name=$SERVER_AMI_NAME"
    -var "target_release=$TARGET_RELEASE" -var "server_instance_type=$SERVER_INSTANCE_TYPE"
    -var "model_path=$MODEL_PATH" -var "gateway_token_budget=$GATEWAY_TOKEN_BUDGET"
    -var "gateway_allowed_models=$GATEWAY_ALLOWED_MODELS"
    -var "fix_step_roles=$FIX_STEP_ROLES" -var "fix_server_role=$FIX_SERVER_ROLE"
    -var "fix_approval_in_code=$FIX_APPROVAL_IN_CODE" -var "fix_untrusted_input=$FIX_UNTRUSTED_INPUT"
    -var "fix_auto_undo=$FIX_AUTO_UNDO" -var "fix_monitor=$FIX_MONITOR"
    -var "attack_advisories=$ATTACK_ADVISORIES" -var "attack_replay=$ATTACK_REPLAY" -var "fault=$FAULT")
}

tofu_apply() {
  tofu_vars
  tf apply -input=false -auto-approve -compact-warnings -no-color "${TOFU_VARS[@]}" "$@"
  save_settings
}

# The settings of the last deploy, so reset.sh changes nothing else even when run without them.
# (Kept next to OpenTofu's state in infra/, which git ignores.)
LAST_DEPLOY="$HERE/infra/last-deploy.tfvars"
save_settings() {
  python3 - "${TOFU_VARS[@]}" >"$LAST_DEPLOY" <<'PY'
import json, sys
args = sys.argv[1:]
for flag, kv in zip(args[::2], args[1::2]):
    k, _, v = kv.partition("=")
    print(f"{k} = {json.dumps(v)}")
PY
}

tofu_destroy() {
  tofu_vars
  tf destroy -input=false -auto-approve -compact-warnings -no-color "${TOFU_VARS[@]}" "$@"
}

# A secret in SSM Parameter Store, written through a private file so it never appears on a command line.
put_secret() {  # put_secret <name> <value>
  local f; f=$(umask 077; mktemp)
  printf '%s' "$2" > "$f"
  aws ssm put-parameter --region "$AWS_REGION" --name "$1" --type SecureString --overwrite --value "file://$f" >/dev/null
  rm -f "$f"
}
