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
- **Infrastructure:** OpenTofu, in [`infra/`](infra/).

## Deploy

You need an AWS account made for learning, with administrator access. AWS CloudShell in `us-west-2`
has everything (AWS CLI, Docker, Python); OpenTofu is downloaded into `/tmp` if it is missing. On
your own computer you need the AWS CLI v2, Docker and Python 3.

```bash
git clone https://github.com/andrewkrug/securing-the-cloud-ai-era-labs.git
cd securing-the-cloud-ai-era-labs/class-app
./deploy.sh
```

It asks for your model API key once (see [The AI model](#the-ai-model)), shows the account it will
deploy into and asks before it creates anything. From an empty account it took 2 min 20 s in testing
(from a laptop); allow up to 15 minutes. The practice servers need about 2 more minutes to register
with Systems Manager before a run can collect from them. Running `./deploy.sh` again updates the app
in place.

## Use

The app has no public address. Open a private tunnel first and leave it running:

```bash
./tunnel.sh                  # http://localhost:8080 reaches the app until you press Ctrl-C
```

The tunnel needs the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
for the AWS CLI. In CloudShell, `tunnel.sh` installs it for you. To see the web page you need a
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

## Remove everything

```bash
./destroy.sh
```

It removes the servers, the app, the network, the data and the saved model key. It takes about 3
minutes. Run it when you finish, because the servers and the NAT instance cost money while they run.

## What it costs

Roughly $0.04 an hour, about $1 a day, while deployed in `us-west-2`: three `t4g.micro` instances
(two practice servers and the NAT instance, about $0.025 an hour), one small Fargate task (about $0.01),
the NAT instance's public IPv4 address ($0.005) and three 8 GB disks. DynamoDB, the gateway endpoints
and the logs cost cents. A NAT instance is used instead of a NAT gateway, which alone would cost
about $1.08 a day. Model calls are extra (see above).

## Renaming

The app and company names are set in one place, `config.env` (`APP_NAME`, `COMPANY_NAME`). AWS
resources are named after `APP_NAME`. If you rename the app, also rename `bin/patchwright` to match
(the CLI takes its name and its `<NAME>_URL` variable from its file name). Destroy before you rename.

## Where the course goes next

The starting version has weak spots on purpose. The labs find them, attack them and fix them, and
add what a production version needs:

- Each workflow step gets its own AWS role (`STEP_ROLE_ARNS`, read in `app/classapp/aws.py`).
- OpenTelemetry traces for every step, model call, tool call, approval and command
  (`app/classapp/hooks.py` is the hook point).
- A model gateway and AWS WAF in front of the model (`MODEL_BASE_URL`).
- A health check that undoes a failed patch automatically.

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

The tests cover the workflow's state machine, the approval check, the plan rules and the web page,
with a scripted model and fake servers. No AWS account or model is needed.
