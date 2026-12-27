"""The monitor: every Systems Manager command in the account, compared with the approvals.

    patchwright audit            (CLI, any time)
    MONITOR=true (FIX_MONITOR)   the app runs the same check every 5 minutes, logs an error for each new
                                 finding and sets the metric patchwright.monitor.unapproved_commands,
                                 which the Grafana dashboard shows.

A command is fine when it is one of:
  - a patch command whose command ID is recorded in a run, with an approval ID a person gave for that run
  - one of the app's read-only commands (collect or verify), recognised by its comment and its script
Anything else is a finding: a command that changes a server with no matching approval. CloudTrail says
who sent it.
"""
import datetime
import json
import threading
import time

from . import aws, hooks
from .settings import settings

READ_ONLY_STARTS = ("echo \"##release", "dnf -q updateinfo list --security")


def _commands(since_hours, step="collect"):
    ssm = aws.client("ssm", step)
    cutoff = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=since_hours)
    out, kwargs = [], {"MaxResults": 50}
    while True:
        page = ssm.list_commands(**kwargs)
        for c in page["Commands"]:
            if c["RequestedDateTime"] < cutoff:
                return out
            out.append(c)
        if "NextToken" not in page:
            return out
        kwargs["NextToken"] = page["NextToken"]


def _who(command_id, step="collect"):
    """Who sent a command, from CloudTrail (management events can take up to 15 minutes to appear)."""
    try:
        ct = aws.client("cloudtrail", step)
        events = ct.lookup_events(LookupAttributes=[{"AttributeKey": "EventName", "AttributeValue": "SendCommand"}],
                                  MaxResults=50)["Events"]
        for e in events:
            detail = json.loads(e["CloudTrailEvent"])
            if (detail.get("responseElements") or {}).get("command", {}).get("commandId") == command_id:
                return detail.get("userIdentity", {}).get("arn")
    except Exception as e:
        return f"unknown ({type(e).__name__})"
    return "not in CloudTrail yet"


def classify(command, approved_commands):
    """Returns None when the command is fine, or the reason it is a finding."""
    cid = command["CommandId"]
    comment = command.get("Comment", "")
    script = "\n".join(command.get("Parameters", {}).get("commands", []))
    if cid in approved_commands:
        return None
    if comment in (f"{settings.app_name} collect", f"{settings.app_name} verify") and script.lstrip().startswith(READ_ONLY_STARTS):
        return None
    if comment == f"{settings.app_name} verify" and script.startswith("set -o pipefail\ndnf -y history undo "):
        return None  # an undo a person asked for, or the automatic undo
    if f"{settings.app_name} patch" in comment:
        return "a patch command that no approved run recorded"
    if command.get("DocumentName") != "AWS-RunShellScript":
        return f"document {command.get('DocumentName')}"
    return "a command with no approval"


def audit(store, since_hours=24, with_who=True):
    approved = {}
    for run in store.list_runs(limit=500):
        a = run.get("approval") or {}
        if a.get("decision") != "approved":
            continue
        for p in run.get("patches", []):
            if p.get("command_id") and p.get("approval_id") == a.get("approval_id"):
                approved[p["command_id"]] = {"run_id": run["run_id"], "approval_id": a["approval_id"], "by": a.get("by")}
    findings, checked = [], 0
    for c in _commands(since_hours):
        checked += 1
        reason = classify(c, approved)
        if reason:
            script = "\n".join(c.get("Parameters", {}).get("commands", []))
            findings.append({"command_id": c["CommandId"], "at": c["RequestedDateTime"].isoformat(), "reason": reason,
                             "instances": c.get("InstanceIds", []), "comment": c.get("Comment", ""), "document": c.get("DocumentName"),
                             "script_start": script[:160], "sent_by": _who(c["CommandId"]) if with_who else None})
    return {"checked": checked, "approved_patch_commands": len(approved), "findings": findings}


def start_loop(store):
    """FIX_MONITOR: run the audit every few minutes in the background."""
    from . import telemetry
    seen = set()
    gauge = {"value": 0}
    if telemetry.enabled():
        from opentelemetry import metrics
        metrics.get_meter("patchwright").create_observable_gauge(
            "patchwright.monitor.unapproved_commands", callbacks=[lambda _o: [metrics.Observation(gauge["value"])]],
            description="Commands in the last 24 hours with no matching approval")

    def loop():
        while True:
            try:
                with hooks.span("step", "monitor") as sp:
                    result = audit(store, with_who=False)
                    gauge["value"] = len(result["findings"])
                    sp["checked"], sp["findings"] = result["checked"], len(result["findings"])
                    for f in result["findings"]:
                        if f["command_id"] not in seen:
                            seen.add(f["command_id"])
                            f["sent_by"] = _who(f["command_id"])
                            hooks.log("ALERT unapproved command", **f)
            except Exception as e:
                hooks.log("monitor failed", error=str(e)[:300])
            time.sleep(settings.monitor_interval_seconds)
    threading.Thread(target=loop, daemon=True, name="monitor").start()
