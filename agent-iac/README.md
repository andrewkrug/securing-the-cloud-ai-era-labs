# An AI coding agent writes the infrastructure, open source tools check it

Day 4 lab: your AI coding assistant writes a small CloudFormation template for the patch management app. Open source
scanners and IAM Access Analyzer check it before anything is deployed, the agent fixes what they find, and a person
decides what to accept and ships the change. The agent works through its own short-session role with a permissions
boundary, so it can propose a deployment but can't ship IAM or public-access changes on its own.

Exposure loop: **Remediate** (find and fix the flaws before deploy, with a person deciding the judgment calls) and
**Deploy in production** (change set, a person's approval, verify, roll back, destroy).

Works with any AI coding assistant (Claude Code, Codex, Gemini CLI or Antigravity, GitHub Copilot, Grok Build and
others), with class AI when an instructor turns it on, or with none: the `flawed/` template is what an agent might
write, so the lab runs the same either way.

## Files

| File | What it is |
|---|---|
| `install-tools.sh` | Installs cfn-lint, Checkov and a pinned, checksum-checked Trivy into `/tmp/iac` (about 530 MB), keeping CloudShell's 1 GB home folder free. |
| `prompts/write.md` | The prompt to paste into your agent: write the template. |
| `prompts/fix.md` | The prompt to paste after the first scan: fix the findings, but leave the judgment calls to a person. |
| `flawed/patch-reports.yaml` | What an agent might write: public bucket, `s3:*` on `*`, `iam:PassRole` on `*`, a retired Python runtime and example keys in the environment. Scan it; never deploy it. |
| `fixed/patch-reports.yaml` | One fixed version, for comparison. |
| `scan.sh` | Runs every check on a template and prints one PASS/FAIL gate: cfn-lint, Checkov, Trivy (HIGH and CRITICAL), Access Analyzer `validate-policy`, `check-no-new-access` and `check-no-public-access`. |
| `extract-policies.py` | Pulls the IAM and bucket policies out of a template as plain JSON, for Access Analyzer. |
| `approved/patch-writer-policy.json` | The most the report writer's role may ever do, as approved by a person. `check-no-new-access` compares against it. |
| `accepted-findings.txt` | Checkov findings a person has accepted, with reasons. Agents must never edit it. |
| `agent-role/agent-boundary.json` | The agent's permissions boundary: read, check, propose a change set for the `patch-reports-lab` stack, and invoke the report writer. Nothing else. |
| `agent-role/agent-trust.json` | Trust policy for the agent's role (replace `ACCOUNT_ID`). |
| `class-ai/opencode.json` | Points the open source opencode agent at class AI (`https://ai.learn.resilientsecurity.cloud/v1`), reading the key from `CLASS_AI_KEY`. Any tool that speaks the OpenAI API works the same way. |

## Run it (AWS CloudShell, us-west-2)

The full steps, with expected results, are in the lab document. In short:

```bash
export AWS_REGION=us-west-2 AWS_DEFAULT_REGION=us-west-2
cd securing-the-cloud-ai-era-labs/agent-iac
bash install-tools.sh && source /tmp/iac/bin/activate

# The agent's role: administrator permissions, capped by a boundary, 15-minute sessions.
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
aws iam create-policy --policy-name agent-iac-boundary --policy-document file://agent-role/agent-boundary.json
sed "s/ACCOUNT_ID/$ACCOUNT/" agent-role/agent-trust.json > /tmp/agent-trust.json
aws iam create-role --role-name agent-iac-role --assume-role-policy-document file:///tmp/agent-trust.json \
  --permissions-boundary arn:aws:iam::$ACCOUNT:policy/agent-iac-boundary --max-session-duration 3600
aws iam attach-role-policy --role-name agent-iac-role --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
aws configure set profile.agent.role_arn arn:aws:iam::$ACCOUNT:role/agent-iac-role
aws configure set profile.agent.credential_source EcsContainer
aws configure set profile.agent.role_session_name agent-iac
aws configure set profile.agent.duration_seconds 900
aws configure set profile.agent.region us-west-2

# Scan what the agent wrote (or the flawed example), fix, scan again.
mkdir -p work && cp flawed/patch-reports.yaml work/template.yaml
./scan.sh work/template.yaml

# The agent proposes; a person reviews and ships.
aws cloudformation create-change-set --profile agent --stack-name patch-reports-lab --change-set-name agent-proposal \
  --change-set-type CREATE --capabilities CAPABILITY_NAMED_IAM --template-body file://work/template.yaml
aws cloudformation execute-change-set --stack-name patch-reports-lab --change-set-name agent-proposal
```

Cost: well under $1. The Access Analyzer custom checks cost $0.002 per call, and the rest is free tier or fractions of a cent.

## Clean up

```bash
BUCKET=patch-reports-$ACCOUNT-us-west-2
aws s3api delete-objects --bucket $BUCKET --delete "$(aws s3api list-object-versions --bucket $BUCKET \
  --query '{Objects: Versions[].{Key:Key,VersionId:VersionId}}' --output json)"
aws cloudformation delete-stack --stack-name patch-reports-lab
aws cloudformation wait stack-delete-complete --stack-name patch-reports-lab
aws iam detach-role-policy --role-name agent-iac-role --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
aws iam delete-role --role-name agent-iac-role
for v in $(aws iam list-policy-versions --policy-arn arn:aws:iam::$ACCOUNT:policy/agent-iac-boundary \
  --query "Versions[?!IsDefaultVersion].VersionId" --output text); do
  aws iam delete-policy-version --policy-arn arn:aws:iam::$ACCOUNT:policy/agent-iac-boundary --version-id $v
done
aws iam delete-policy --policy-arn arn:aws:iam::$ACCOUNT:policy/agent-iac-boundary
sed -i '/^\[profile agent\]/,/^\[/{/^\[profile agent\]/d;/^\[/!d}' ~/.aws/config
deactivate; rm -rf /tmp/iac /tmp/agent-trust.json work
```

## Your assistant in CloudShell

Install command-line agents under `/tmp` (CloudShell's home folder holds only 1 GB) and start them in this folder
with `AWS_PROFILE=agent`, so their AWS calls use the fenced role. Keep their approval prompts on. Moving npm is not
enough: on first start Copilot CLI unpacks about 380 MB into `~/.cache`, and Codex about 120 MB into `~/.codex`
(measured in CloudShell, 2026-12-28). `XDG_CACHE_HOME` and `CODEX_HOME` move those to `/tmp` too; the home folder
then grows by about 2 MB. `/tmp` is emptied when the session ends, so a tool may ask you to sign in again.

```bash
export npm_config_cache=/tmp/npm-cache npm_config_prefix=/tmp/agent PATH=/tmp/agent/bin:$PATH
export XDG_CACHE_HOME=/tmp/agent-cache CODEX_HOME=/tmp/agent-codex
npm install -g @anthropic-ai/claude-code   # then: AWS_PROFILE=agent claude
npm install -g @openai/codex               # then: AWS_PROFILE=agent codex
npm install -g @google/gemini-cli          # then: AWS_PROFILE=agent gemini
npm install -g @github/copilot             # then: AWS_PROFILE=agent copilot
```

Class AI, when your instructor has turned it on: create a key under Connect AI on the course site, then

```bash
npm install -g opencode-ai
cp class-ai/opencode.json .
read -rsp "Class AI key: " CLASS_AI_KEY && export CLASS_AI_KEY && echo
AWS_PROFILE=agent opencode -m classai/gpt-oss-20b
```

Editor and browser assistants (Antigravity, Copilot in VS Code, Grok Build, a chat window) work too: paste the
prompt, then bring the template into CloudShell with `cat > work/mine.yaml` or Actions > Upload file. Running an
agent with `AWS_PROFILE=agent` in your own CloudShell is a habit, not a hard fence: it can still reach your
credentials. Remove everything with `rm -rf /tmp/agent /tmp/npm-cache /tmp/agent-cache /tmp/agent-codex opencode.json`.
