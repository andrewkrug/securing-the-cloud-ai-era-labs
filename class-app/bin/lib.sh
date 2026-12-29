# Shared helpers for deploy.sh, destroy.sh and tunnel.sh. Source it after config.env.

TOFU_VERSION=1.12.5
# SHA-256 of the release zips, from tofu_1.12.5_SHA256SUMS on the v1.12.5 GitHub release. Pinned here,
# not downloaded next to the binary, so a tampered release can't also supply a matching checksum.
TOFU_SHA256_AMD64=dade9650e6b74fc7a8b986bd8717497d32f9e09cf82e479afef4977fa3085536
TOFU_SHA256_ARM64=528f4eea63452bbddb30fa4f1780b57fac8d7676f9dda0f772e847bb62c1260a

# Provider plugins are big. Keep them in /tmp, so CloudShell's 1 GB home folder stays free.
# OpenTofu's state is kept in an S3 bucket in your own account (see tofu_init), not in this folder, so
# plan.sh, reset.sh and destroy.sh still work from a new CloudShell session or a fresh clone.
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
  # Unpacked under another name and then moved, so a download cut off halfway never leaves a broken tofu.
  (cd "$(dirname "$TOFU")" && python3 -c "import sys, zipfile; open('tofu.part', 'wb').write(zipfile.ZipFile(sys.argv[1]).read('tofu'))" "$zip")
  chmod +x "$TOFU.part" && mv "$TOFU.part" "$TOFU"
  rm -f "$zip"
}

tf() { "$TOFU" -chdir="$HERE/infra" "$@"; }

# The app image's tag: a hash of the app's files and the saved data, so an unchanged app keeps its image.
app_image_tag() {
  (cd "$HERE/app" && find . -type f ! -path '*/__pycache__/*' ! -path './tests/*' ! -path './.venv/*' ! -path './.pytest_cache/*' -print0 | sort -z | xargs -0 sha256sum; sha256sum ../data/*.json) | sha256sum | cut -c1-12
}

# --- Where OpenTofu keeps its state: an S3 bucket in your own account ---
# CloudShell can give you a new, empty home folder (a new sign-in, or a long break), so the state is not
# kept there. deploy.sh makes the bucket: private (Block Public Access), versioned, encrypted, HTTPS only.
# OpenTofu locks the state with a lock file next to it (no DynamoDB table). The settings of the last
# deploy (for reset.sh) are kept in the same bucket. destroy.sh deletes the bucket last.
state_names() {
  account=${account:-$(aws sts get-caller-identity --query Account --output text)}
  STATE_BUCKET=${STATE_BUCKET:-$(printf '%s' "$APP_NAME-tofu-state-$account-$AWS_REGION" | tr 'A-Z_' 'a-z-' | cut -c1-63)}
  STATE_KEY="$APP_NAME/terraform.tfstate"
  SETTINGS_KEY="$APP_NAME/last-deploy.tfvars"
}

state_bucket_exists() {
  aws s3api head-bucket --bucket "$STATE_BUCKET" --expected-bucket-owner "$account" >/dev/null 2>&1
}

make_state_bucket() {  # safe to run again: each setting is put back as it should be
  if ! state_bucket_exists; then
    step "Making the bucket for OpenTofu's state: s3://$STATE_BUCKET"
    if [ "$AWS_REGION" = us-east-1 ]; then
      aws s3api create-bucket --bucket "$STATE_BUCKET" --region "$AWS_REGION" >/dev/null
    else
      aws s3api create-bucket --bucket "$STATE_BUCKET" --region "$AWS_REGION" \
        --create-bucket-configuration LocationConstraint="$AWS_REGION" >/dev/null
    fi
    aws s3api wait bucket-exists --bucket "$STATE_BUCKET" --expected-bucket-owner "$account"
  fi
  aws s3api put-public-access-block --bucket "$STATE_BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  aws s3api put-bucket-versioning --bucket "$STATE_BUCKET" --versioning-configuration Status=Enabled
  aws s3api put-bucket-encryption --bucket "$STATE_BUCKET" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
  aws s3api put-bucket-policy --bucket "$STATE_BUCKET" --policy "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"HttpsOnly\",\"Effect\":\"Deny\",\"Principal\":\"*\",\"Action\":\"s3:*\",\"Resource\":[\"arn:aws:s3:::$STATE_BUCKET\",\"arn:aws:s3:::$STATE_BUCKET/*\"],\"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}}}]}"
  # Old copies of the state are kept for 30 days (the newest 10 for longer), then deleted.
  aws s3api put-bucket-lifecycle-configuration --bucket "$STATE_BUCKET" --lifecycle-configuration \
    '{"Rules":[{"ID":"old-state-versions","Status":"Enabled","Filter":{},"NoncurrentVersionExpiration":{"NoncurrentDays":30,"NewerNoncurrentVersions":10},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":1}}]}' >/dev/null
  aws s3api put-bucket-tagging --bucket "$STATE_BUCKET" \
    --tagging "TagSet=[{Key=App,Value=$APP_NAME},{Key=ManagedBy,Value=deploy.sh}]"
}

# A lock left behind by a run that was cut off (CloudShell stopped, the tab closed) would block every
# later run. Remove it when that run can't still be going: it was on this machine and no OpenTofu is
# running here, or it is over an hour old. Otherwise ask (or, with -y, stop and say what to do).
clear_stale_lock() {
  local lock who age op host answer
  lock=$(aws s3 cp "s3://$STATE_BUCKET/$STATE_KEY.tflock" - 2>/dev/null) || return 0
  [ -n "$lock" ] || return 0
  read -r who age op < <(python3 -c '
import datetime, json, sys
l = json.loads(sys.stdin.read() or "{}")
try:
    t = datetime.datetime.fromisoformat(l.get("Created", "")[:26].rstrip("Z")).replace(tzinfo=datetime.timezone.utc)
    age = int((datetime.datetime.now(datetime.timezone.utc) - t).total_seconds() // 60)
except ValueError:
    age = 0
op = (l.get("Operation") or "run").replace("OperationType", "").lower()
print(l.get("Who") or "unknown", age, op)' <<<"$lock")
  host=${who#*@}
  echo "OpenTofu's state is locked by an earlier $op ($who, $age min ago)."
  if { [ "$host" = "$(uname -n)" ] && ! pgrep -f "tofu -chdir=$HERE/infra" >/dev/null; } || [ "$age" -ge 60 ]; then
    echo "That run is no longer going (it was cut off), so the lock is removed."
  elif [ -z "${assume_yes:-}" ] && [ -t 0 ]; then
    read -r -p "Was that run cut off (for example a CloudShell session that ended)? Remove the lock? [y/N] " answer
    [ "$answer" = "y" ] || [ "$answer" = "Y" ] || { echo "Stopped. Wait for the other run to finish." >&2; exit 1; }
  else
    echo "If no other run is going, run this again without -y and answer y to remove the lock." >&2
    exit 1
  fi
  aws s3 rm --quiet "s3://$STATE_BUCKET/$STATE_KEY.tflock"
}

# True when there is no state anywhere: no bucket and no infra/terraform.tfstate from before the move.
nothing_deployed() {
  state_names
  ! state_bucket_exists && [ ! -s "$HERE/infra/terraform.tfstate" ]
}

# Prepare OpenTofu with the state in S3. "tofu_init create" (deploy.sh) makes the bucket if needed.
# A deployment made before the state moved to S3 (state in infra/terraform.tfstate) is moved there once.
tofu_init() {
  local local_state="$HERE/infra/terraform.tfstate" local_settings="$HERE/infra/last-deploy.tfvars"
  local migrate=(-reconfigure)
  state_names
  step "Preparing OpenTofu (state in s3://$STATE_BUCKET)"
  if [ "${1:-}" = create ] || [ -s "$local_state" ] || ! state_bucket_exists; then
    make_state_bucket
  fi
  if [ -s "$local_state" ]; then
    if aws s3api head-object --bucket "$STATE_BUCKET" --key "$STATE_KEY" >/dev/null 2>&1; then
      echo "The bucket already has the state; infra/terraform.tfstate is not used (kept as terraform.tfstate.old)."
    else
      echo "Moving the state from infra/terraform.tfstate to the bucket (a copy stays in terraform.tfstate.old)."
      cp "$local_state" "$local_state.old"
      rm -f "$TF_DATA_DIR/terraform.tfstate"   # forget the old local backend, so init sees the move
      migrate=(-migrate-state -force-copy)
    fi
  fi
  tf init -input=false -no-color "${migrate[@]}" \
    -backend-config="bucket=$STATE_BUCKET" -backend-config="key=$STATE_KEY" -backend-config="region=$AWS_REGION" \
    -backend-config="encrypt=true" -backend-config="use_lockfile=true" >/dev/null
  if [ -e "$local_state" ]; then
    [ -e "$local_state.old" ] || mv "$local_state" "$local_state.old"
    rm -f "$local_state" "$local_state.backup"
  fi
  if [ -s "$local_settings" ]; then
    aws s3api head-object --bucket "$STATE_BUCKET" --key "$SETTINGS_KEY" >/dev/null 2>&1 ||
      aws s3 cp --quiet "$local_settings" "s3://$STATE_BUCKET/$SETTINGS_KEY"
    rm -f "$local_settings"
  fi
  clear_stale_lock
  mkdir -p "$TF_DATA_DIR"
  aws s3 cp --quiet "s3://$STATE_BUCKET/$SETTINGS_KEY" "$LAST_DEPLOY" 2>/dev/null || rm -f "$LAST_DEPLOY"
}

# Delete the state bucket and every version in it. destroy.sh runs this last, after everything else is gone.
remove_state_bucket() {
  state_bucket_exists || return 0
  step "Removing the bucket for OpenTofu's state: s3://$STATE_BUCKET"
  python3 - "$STATE_BUCKET" "$AWS_REGION" <<'EOF'
import json, subprocess, sys
bucket, region = sys.argv[1], sys.argv[2]
def s3api(*args):
    out = subprocess.run(["aws", "s3api", *args, "--bucket", bucket, "--region", region, "--output", "json"],
                         capture_output=True, text=True, check=True).stdout
    return json.loads(out or "{}")
while True:
    page = s3api("list-object-versions", "--max-items", "1000")
    objs = [{"Key": v["Key"], "VersionId": v["VersionId"]}
            for v in (page.get("Versions") or []) + (page.get("DeleteMarkers") or [])]
    if not objs:
        break
    s3api("delete-objects", "--delete", json.dumps({"Objects": objs, "Quiet": True}))
EOF
  aws s3api delete-bucket --bucket "$STATE_BUCKET" --region "$AWS_REGION"
  echo "Removed s3://$STATE_BUCKET"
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
    -var "attack_advisories=$ATTACK_ADVISORIES" -var "attack_replay=$ATTACK_REPLAY" -var "fault=$FAULT"
    -var "server_logs=$SERVER_LOGS")
}

tofu_apply() {
  local log; log=$(mktemp)
  tofu_vars
  local try
  # A run that was cut off can leave resources that AWS made but the state never recorded. Take them
  # over (tofu import) and try again, instead of failing on "already exists" for ever.
  for try in 1 2 3 4; do
    tf apply -input=false -auto-approve -compact-warnings -no-color "${TOFU_VARS[@]}" "$@" 2>&1 | tee "$log" && break
    [ "$try" -lt 4 ] && adopt_existing "$log" "$@" || { rm -f "$log"; return 1; }
    step "Trying again with those resources taken over"
  done
  rm -f "$log"
  save_settings
}

# Find the "already exists" errors in an apply's output and import each of those resources into the
# state. Returns 1 if there were none, or one of them can't be taken over.
adopt_existing() {
  local log=$1; shift
  local found="" addr type name id ns vpc vars=() a
  for a in "$@"; do case "$a" in -target=*) ;; *) vars+=("$a") ;; esac; done
  while IFS=$'\t' read -r addr type name; do
    [ -n "$addr" ] || continue
    id=""
    case "$type" in
      aws_iam_role|aws_iam_instance_profile|aws_cloudwatch_log_group|aws_ecr_repository|aws_dynamodb_table)
        id=$name ;;
      aws_ecs_service)
        [ -n "$name" ] || { name=${addr#aws_ecs_service.}; name=${name%%[*}; [ "$name" = app ] && name=$APP_NAME || name="$APP_NAME-$name"; }
        id="$APP_NAME/$name" ;;
      aws_service_discovery_service)
        ns=$(tf state show -no-color aws_service_discovery_private_dns_namespace.main 2>/dev/null | awk '$1 == "id" {gsub(/"/, "", $3); print $3}')
        id=$(aws servicediscovery list-services --filters "Name=NAMESPACE_ID,Values=$ns,Condition=EQ" \
               --query "Services[?Name=='$name'].Id | [0]" --output text 2>/dev/null) ;;
      aws_security_group)
        vpc=$(tf state show -no-color aws_vpc.main 2>/dev/null | awk '$1 == "id" {gsub(/"/, "", $3); print $3}')
        id=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=$name" "Name=vpc-id,Values=$vpc" \
               --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null) ;;
    esac
    if [ -z "$id" ] || [ "$id" = None ]; then
      echo "$addr ($name) already exists in AWS but can't be taken over automatically." >&2; return 1
    fi
    echo "Taking over $addr ($id), made by a run that was cut off."
    tf import -input=false -no-color "${TOFU_VARS[@]}" ${vars[@]+"${vars[@]}"} "$addr" "$id" >/dev/null || return 1
    found=1
  done < <(python3 - "$log" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
for block in re.split(r"\n(?=Error: )", text):
    if not block.startswith("Error: "):
        continue
    if not re.search(r"already ?exists|AlreadyExists|not idempotent|Duplicate|ConflictingDomainExists", block, re.I):
        continue
    m = re.search(r"^\s*with ([\w.\[\]\"-]+),", block, re.M)
    if not m:
        continue
    addr = m.group(1)
    name = re.search(r"^Error: [^(\n]*\(([^)\n]+)\)", block)
    print(f"{addr}\t{addr.split('.')[0]}\t{name.group(1) if name else ''}")
PY
)
  [ -n "$found" ]
}

# The settings of the last deploy, so reset.sh changes nothing else even when run without them.
# (Kept in the state bucket; tofu_init copies them to /tmp.)
LAST_DEPLOY="$TF_DATA_DIR/last-deploy.tfvars"
save_settings() {
  mkdir -p "$TF_DATA_DIR"
  python3 - "${TOFU_VARS[@]}" >"$LAST_DEPLOY" <<'PY'
import json, sys
args = sys.argv[1:]
for flag, kv in zip(args[::2], args[1::2]):
    k, _, v = kv.partition("=")
    print(f"{k} = {json.dumps(v)}")
PY
  aws s3 cp --quiet "$LAST_DEPLOY" "s3://$STATE_BUCKET/$SETTINGS_KEY"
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
