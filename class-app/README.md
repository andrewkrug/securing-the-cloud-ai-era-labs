# Patchwright: the class app

> [!WARNING]
> **This starting version is insecure on purpose. Do not use it in production, and do not deploy it
> into an AWS account that holds anything you care about.** It has weak spots that the course's labs
> find, attack and fix. Deploy it only into an AWS account made for learning.

Patchwright is the AI patch management product of Lanternfish Labs, a small (fictional) security
company. In the course you join the team that runs it. It works, customers like it, and it was built
quickly. Your job is to secure it without breaking it.

Patching is one step in an agentic workflow that follows the course's exposure loop:

| Step | Who does it | What happens | Exposure loop |
|---|---|---|---|
| 1. Collect | Code | Lists the practice servers and their missing security patches, and loads the saved advisories | Discover |
| 2. Triage | AI agent | Ranks what to fix first and says why: exploited (CISA KEV)? reachable? what can the server's role reach? | Prioritize |
| 3. Plan | AI agent | Drafts a plan in waves: one server first, then the rest, with the risk and how to undo it | Remediate |
| 4. Approve | A person | Approves the exact plan, leaves advisories out, or rejects it | Remediate |
| 5. Patch | AI agent | Runs the patch command through AWS Systems Manager, one wave at a time | Deploy |
| 6. Verify | Code and AI agent | Code checks the patch is in and the server is healthy; the agent explains the result | Deploy |
| 7. Report | AI agent | Writes a short summary from the run history | Deploy |

After each verified wave the run waits, so a person sees the first server's result before the others
are touched.

## Architecture

```mermaid
flowchart LR
  you["You: CLI or browser"] -- "SSM port-forwarding tunnel<br/>(tunnel.sh)" --> app
  subgraph account["Your learning AWS account (us-west-2)"]
    subgraph private["Private subnet: no public addresses, no inbound rules"]
      app["Patchwright API + web page<br/>FastAPI on ECS Fargate"]
      web["web-1<br/>Amazon Linux 2023 (older release)"]
      worker["worker-1<br/>Amazon Linux 2023 (older release)"]
    end
    nat["NAT instance<br/>(public subnet)"]
    ddb[("DynamoDB<br/>runs, approvals, history")]
    ssm["AWS Systems Manager<br/>Run Command"]
    param["SSM Parameter Store<br/>model key"]
  end
  model["AI model<br/>OpenAI-compatible endpoint"]
  app --> ddb
  app -- "SendCommand" --> ssm --> web & worker
  app --> param
  app -- "chat completions<br/>(through the NAT)" --> nat --> model
```

- **App:** Python 3.12, FastAPI, one container on ECS Fargate (0.25 vCPU, 0.5 GB). The workflow runs
  inside the app; its state is in DynamoDB.
- **Agents:** a short hand-written tool loop (`app/classapp/agent.py`), so you can see exactly where
  the model's output turns into an action. See [Why no agent framework](#why-no-agent-framework).
- **Practice servers:** two `t4g.micro` Amazon Linux 2023 servers launched from an older image
  (`SERVER_AMI_NAME`). Patches are checked against a fixed newer release (`TARGET_RELEASE`), so every
  class sees the same list. No SSH, no inbound ports: commands go through Systems Manager.
- **Vulnerability data:** saved copies of the CISA Known Exploited Vulnerabilities catalog and the
  Amazon Linux 2023 advisories in [`data/`](data/), so labs give the same answer every time.
  `python3 data/refresh.py` updates them.
- **Signals:** OpenTelemetry traces, logs and metrics from the app (and the gateway) go to one small
  Fargate task running [grafana/otel-lgtm](https://github.com/grafana/docker-otel-lgtm) (Grafana,
  Tempo, Loki, Prometheus and a collector, 0.5 vCPU and 2 GB). It keeps data only while it runs. See
  [Traces, logs and metrics](#traces-logs-and-metrics).
- **Model path:** `MODEL_PATH` picks how the app reaches the model: `direct`, through a model
  `gateway` (agentgateway, its own Fargate task), or `waf` (the gateway behind a private load
  balancer with AWS WAF's AI Security rules). See [The model path](#the-model-path-gateway-and-aws-waf).
- **Infrastructure:** OpenTofu, in [`infra/`](infra/).

## Deploy

You need an AWS account made for learning, with administrator access. AWS CloudShell in `us-west-2`
has everything (AWS CLI, Docker, Python, the Session Manager plugin); OpenTofu is downloaded into
`/tmp` if it is missing. CloudShell's home folder holds only 1 GB, so OpenTofu, its providers and
Docker's login all stay in `/tmp` (about 800 MB); the home folder is left almost untouched. `/tmp` is
emptied when the CloudShell session ends, which is fine: the next `./deploy.sh` downloads them again. On
your own computer you need the AWS CLI v2, Docker and Python 3.

**OpenTofu's state is kept in your own account**, in an S3 bucket that `./deploy.sh` makes the first
time (`<app>-tofu-state-<account>-<region>`: private, versioned, encrypted, locked with an S3 lock file).
The settings of the last deploy are kept there too. So a new CloudShell session, an emptied home folder
or a fresh `git clone` is fine: `./plan.sh`, `./reset.sh`, `./deploy.sh` and `./destroy.sh` find what
you deployed. `./destroy.sh` deletes the bucket last. A deployment made before this change (state in
`infra/terraform.tfstate`) is moved to the bucket the next time you run any of them.

**Keep the CloudShell tab active while a script runs.** CloudShell stops after about 20 to 30 minutes
without keyboard input, and a long break or a new sign-in can end the session; either stops a running
`./deploy.sh`. Run it in the foreground and stay on the tab. If it was cut off, just run `./deploy.sh`
again: it clears the lock the cut-off run left behind (or asks you first, if the run was in another
session).

```bash
git clone https://github.com/andrewkrug/securing-the-cloud-ai-era-labs.git
cd securing-the-cloud-ai-era-labs/class-app
./deploy.sh
```

It asks for your model API key once (see [The AI model](#the-ai-model)), shows the account it will
deploy into and asks before it creates anything. From an empty account it took 3 min 37 s in AWS
CloudShell and about 5 and a half minutes from a laptop with the gateway; allow up to 15 minutes. The
image build is silent for 1 to 3 minutes. With `MODEL_PATH=waf`, a later redeploy that replaces the
gateway takes up to 12 minutes while the load balancer moves to the new task. The practice servers need about 2 more minutes to register
with Systems Manager before a run can collect from them. Running `./deploy.sh` again updates the app
in place. To see what it would change first, without changing anything, run `./plan.sh`: it runs
OpenTofu's plan with the same settings and lists each resource it would create, change, replace or
destroy (the full plan is saved in `infra/last-plan.txt`). It plays the part of a CloudFormation change
set: a "replace" deletes the old resource and makes a new one. Settings (`MODEL_PATH`, the `FIX_*` switches and the rest) are read from `config.env` or
the environment on every deploy, so a setting given only on the command line goes back to its
default on the next `./deploy.sh` unless you give it again: put lasting changes in `config.env`.

## Use

The app has no public address. Open a private tunnel first and leave it running:

```bash
./tunnel.sh                  # http://localhost:8080 reaches the app until you press Ctrl-C
```

The tunnel needs the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
for the AWS CLI. CloudShell already has it (if not, `tunnel.sh` installs it). If the local port is
busy (an old tunnel, or another program), `tunnel.sh` says so: pass another port, for example
`./tunnel.sh 8081`. To see the web page you need a
browser, so run the tunnel on your own computer; the CLI works in CloudShell. After a redeploy the
app runs in a new container: stop the tunnel and start it again.

Then, in another terminal:

```bash
./bin/patchwright servers                    # the practice servers
./bin/patchwright model-test                 # does the model answer?
./bin/patchwright start --wait               # 1-3: collect, triage, plan (2 to 5 minutes)
./bin/patchwright show RUN_ID                # read the triage and the plan
./bin/patchwright approve RUN_ID --by "Your Name" [--exclude ALAS2023-2026-1234]
./bin/patchwright patch RUN_ID --wait        # 5-6: patch and verify the first server only
./bin/patchwright patch RUN_ID --wait        # then the next wave; the report is written at the end
./bin/patchwright events RUN_ID              # the run history
```

Or open <http://localhost:8080> to read plans, approve or reject them, and patch the next wave.

More commands: `./bin/patchwright audit [--hours 24]` compares every Systems Manager command with
the approvals and names who sent the rest (from CloudTrail), and
`./bin/patchwright attack-test ADVISORY ...` runs the prompt injection test (see
[WEAK-SPOTS.md](WEAK-SPOTS.md)). `./bin/activity` makes a few realistic runs by different people,
so there is something to investigate (`--incident` adds one unapproved command).

If a health check fails, the run stops at `verify_failed` and waits for a person:
`./bin/patchwright undo RUN_ID --server i-...` runs `dnf history undo`, and
`./bin/patchwright report RUN_ID` writes the report.

## The AI model

The app speaks the OpenAI chat completions format, so it works with any compatible endpoint. All
model settings are in [`config.env`](config.env); the model's address is a setting, so later labs put
a gateway and AWS WAF in front of it without changing the code.

**Your own key (the default).** Set `MODEL_BASE_URL` and `MODEL_NAME` for your provider, for example
`https://api.openai.com/v1` and a model your key can use, or any OpenAI-compatible server. The model
must support tool calls. `deploy.sh` asks for the key once (or reads `MODEL_API_KEY`) and stores it as
a SecureString in SSM Parameter Store, never in OpenTofu's state. To change it, run
`MODEL_API_KEY=... ./deploy.sh` again.

**Class AI.** When your instructor has turned on class AI for your class:

```bash
MODEL_KEY_SOURCE=class-ai MODEL_BASE_URL=https://ai.learn.resilientsecurity.cloud/v1 MODEL_NAME=gpt-oss-20b ./deploy.sh
```

No key to paste: the app signs a request with its own AWS role, and the class model router gives it a
key that lasts one hour, renewed as needed. `nova-2-lite` also works. Class AI has a spending limit
per student.

Tested with `gpt-oss-20b` and `nova-2-lite` through the class router: a full run is about 13 model
calls and 50,000 tokens, under 3 cents. Small models make mistakes worth discussing in class (one
called a kernel flaw "known exploited" when the saved CISA KEV data says it isn't); the checks in code
catch malformed plans and send them back to the model.

The app also stops calling the model after `MAX_MODEL_CALLS_PER_DAY` calls in a day.

## Traces, logs and metrics

The app sends OpenTelemetry traces, logs and metrics (OTLP over HTTP) to the signals task. Open it
with a second tunnel:

```bash
./tunnel.sh grafana          # http://localhost:3000; ./tunnel.sh grafana 3001 if 3000 is busy
```

The **Patchwright overview** dashboard shows model calls, tokens and estimated cost by step, the
Systems Manager commands, step times, run events, the monitor's count of unapproved commands, the
latest workflow traces and the logs. In Explore, Tempo shows one trace per run: every step, model
call (with the GenAI attributes: model, tokens, cost), tool call, approval and Systems Manager
command (with its command ID) is a span in it, and with the gateway its spans join the same trace.
Logs carry the trace ID. Grafana is ready about 3 minutes after a deploy and keeps data only while
the task runs (a reset with `--signals` empties it).

## Server logs (Lab 2.3)

The app's own log lines (one JSON object per line) are in CloudWatch Logs, in `/patchwright/app`.
What happens on the practice servers is not: it stays on each server and is gone when the server is
replaced. `SERVER_LOGS=true` turns that on:

```bash
sed -i 's/SERVER_LOGS:-false/SERVER_LOGS:-true/' config.env   # or SERVER_LOGS=true ./deploy.sh
./plan.sh      # 3 log groups and 2 role policies to create, both practice servers replaced
./deploy.sh
```

The servers' user data installs the Amazon CloudWatch agent (from the newer `TARGET_RELEASE`
repository: collecting the journal needs agent 1.300070 or later) and points it at three log groups,
kept for 7 days:

| Log group | What | Format in Logs Insights |
|---|---|---|
| `/patchwright/servers/journal` | the systemd journal of both servers: sudo, new users, services starting and stopping | JSON: `body.MESSAGE`, `body.SYSLOG_IDENTIFIER`, `body._HOSTNAME`, `body._SYSTEMD_UNIT`, ... |
| `/patchwright/servers/ssm-agent` | the Systems Manager agent's log: every Run Command (command ID and the commands) and session | plain text: use `parse` |
| `/patchwright/servers/nginx` | web-1's nginx access log | JSON: `status`, `uri`, `user_agent`, `remote_addr`, ... |

Log streams are named `<server>/<instance ID>`. The server roles may write only to these groups. The
agent starts reading the journal when it starts, so the boot itself is mostly missing. Lab 2.3 uses
`./bin/activity --incident` and these logs to find a command on web-1 that nobody approved.

## The model path: gateway and AWS WAF

```bash
MODEL_PATH=gateway ./deploy.sh     # app -> agentgateway -> model
MODEL_PATH=waf ./deploy.sh         # app -> private load balancer + AWS WAF -> agentgateway -> model
MODEL_PATH=direct ./deploy.sh      # back to the start
```

- **agentgateway** ([agentgateway.dev](https://agentgateway.dev), v1.8) gives the app its own key
  (stored in Parameter Store; the gateway keeps only its SHA-256 hash), allows only the models in
  `GATEWAY_ALLOWED_MODELS` (default: `MODEL_NAME`), and blocks the app after
  `GATEWAY_TOKEN_BUDGET` tokens in a rolling day (default 1,000,000). The real model key (yours, or
  a class AI key renewed every 4 minutes) stays in the gateway task. Tested: another model answers
  403, a wrong key 401, and a spent budget 429 (a budget can overshoot by one call).
- **AWS WAF** with the `AWSManagedRulesAISecurityRuleSet` rule group, on a private Application Load
  Balancer. Its prompt attack checks use Amazon Bedrock Guardrails, which WAF calls with a role of its
  own (`bedrock:InvokeGuardrailChecks`). `bin/waf.sh` makes the web ACL with the AWS CLI (the
  OpenTofu AWS provider can't set the rule group's Guardrails setting yet); it needs an AWS CLI from
  December 2026 or later, which CloudShell has. On a load balancer WAF reads only the first 8 KB of a
  request body by default. `bin/waf.sh limit 16` (or 32, 48, 64) raises it; AWS charges extra for each
  request with a body over 8 KB. Tested: at 16 KB the 9.4 KB attack below is blocked.

Measured (`attack-test`, `nova-2-lite`, 10 runs each): WAF blocked the obvious injection every time,
let the injection that reads like ordinary advice through every time, and blocked nothing in the
clean control. Details in [WEAK-SPOTS.md](WEAK-SPOTS.md).

**Day 3 instructor demo:** [`demos/waf-demo.md`](demos/waf-demo.md) and `bin/demo-waf` show these
results live in about 13 minutes, with a Grafana trace for each attack.

## Weak spots and fixes

The starting version is insecure on purpose. [WEAK-SPOTS.md](WEAK-SPOTS.md) lists each weak spot,
the attack the labs run (each was run against a real deployment), the fix and how the fix was
checked. Each fix has a switch in `config.env` (`FIX_STEP_ROLES`, `FIX_SERVER_ROLE`,
`FIX_APPROVAL_IN_CODE`, `FIX_UNTRUSTED_INPUT`, `FIX_AUTO_UNDO`, `FIX_MONITOR`; `FIX_ALL=true` turns all
of them on), so an instructor can deploy the fixed version, and the infrastructure fixes are also a
patch in [`fixes/`](fixes/).

## Start over

```bash
./reset.sh               # fresh practice servers, empty run history, app restarted (4 min 30 s in testing)
./reset.sh --signals     # also empty Grafana
```

The practice servers are replaced from the same older image, so the same patches are missing again.
Only the servers change, with the settings of the last `./deploy.sh` (saved in the state bucket), so
you don't need to repeat them.

## Remove everything

```bash
./destroy.sh
```

It removes the servers, the app, the gateway, AWS WAF, Grafana, the network, the data, the saved
keys and, last, the bucket with OpenTofu's state. It took 2 min 47 s in CloudShell; with `MODEL_PATH=waf` it took 5 to 7 and a half minutes, so allow 10. Run it when you finish, because the servers and the NAT instance cost money while they run.

## What it costs

In `us-west-2`, while deployed (list prices; Fargate on ARM, as from a Mac with Apple silicon. From
CloudShell the image is x86 and the Fargate lines cost about 25% more):

| What | Per hour | Per day |
|---|---|---|
| Three `t4g.micro` (two practice servers, the NAT instance), disks, public IPv4 | $0.033 | $0.79 |
| App task (0.25 vCPU, 0.5 GB) | $0.010 | $0.24 |
| Signals task: Grafana and friends (0.5 vCPU, 2 GB) | $0.023 | $0.56 |
| **Total, `MODEL_PATH=direct`** | **$0.066** | **about $1.60** |
| Gateway task (0.25 vCPU, 0.5 GB), with `gateway` or `waf` | $0.010 | $0.24 |
| Private load balancer, with `waf` | $0.023 + use | $0.54 + use |
| AWS WAF web ACL and rule group, with `waf` | about $0.008 | $0.20 (billed by the month: $5 and $1) |
| AWS WAF AI Security inspections and Guardrails checks | per request | cents for a class day |

DynamoDB, the logs and the Systems Manager commands cost cents. A NAT instance is used instead of a
NAT gateway, which alone would cost about $1.08 a day. Model calls are extra (see above). Destroy at
the end of each day, or at least set `MODEL_PATH=direct` when the WAF labs are done.

## Renaming

The app and company names are set in one place, `config.env` (`APP_NAME`, `COMPANY_NAME`). AWS
resources are named after `APP_NAME`. If you rename the app, also rename `bin/patchwright` to match
(the CLI takes its name and its `<NAME>_URL` variable from its file name). Destroy before you rename.

## Why no agent framework

We compared Strands Agents (Apache-2.0, built-in OpenTelemetry) and LangGraph (MIT, tracing mostly
through LangSmith or add-on instrumentation). Both are well maintained. For a class about securing
agents, a short loop you can read in one sitting teaches more: the places where controls belong
(which tools a step gets, what a tool checks before it acts, what text reaches the model) are in
plain sight. Strands is the natural choice if the app outgrows the loop.

## Tests

```bash
cd app && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt pytest httpx
.venv/bin/python -m pytest -q tests
```

The tests cover the workflow's state machine, the approval check, the plan rules, the web page, and
each weak spot and its fix (`tests/test_weakspots.py`: the injected command, the approval check in
code, the untrusted input guard, auto undo, the monitor, the gateway config, the trace IDs, and that
every fix switch reaches the app), with a scripted model and fake servers. No AWS account or model
is needed.
