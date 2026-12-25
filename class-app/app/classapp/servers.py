"""The practice servers: inventory from EC2, and commands through AWS Systems Manager Run Command.

There is no SSH and no inbound port. Each function takes the workflow step it runs for, so each
step can have its own AWS role later (see aws.py).
"""
import json
import re
import time

from . import aws, hooks
from .settings import settings

ADVISORY_ID = re.compile(r"^ALAS2023(?:[A-Z]+)?-\d{4}-\d+$")
INSTANCE_ID = re.compile(r"^i-[0-9a-f]{8,17}$")
# Run Command runs through the SSM agent, so upgrading the agent from inside a command cuts the command
# off. Systems Manager updates its own agent (AWS-UpdateSSMAgent), so patches leave it alone.
EXCLUDE = "--exclude=amazon-ssm-agent"


class ServerError(Exception):
    pass


def check_ids(server_ids=(), advisory_ids=()):
    """IDs go into shell commands, so their shape is checked first."""
    for s in server_ids:
        if not INSTANCE_ID.match(str(s)):
            raise ServerError(f"Not a server ID: {s!r}")
    for a in advisory_ids:
        if not ADVISORY_ID.match(str(a)):
            raise ServerError(f"Not an Amazon Linux 2023 advisory ID: {a!r}")


# --- Inventory ---

def inventory(step="collect"):
    """Running practice servers, with what decides their risk: role, reachability and AWS access."""
    ec2 = aws.client("ec2", step)
    iam = aws.client("iam", step)
    found = []
    pages = ec2.get_paginator("describe_instances").paginate(Filters=[
        {"Name": f"tag:{settings.practice_tag}", "Values": ["true"]},
        {"Name": "instance-state-name", "Values": ["running"]},
    ])
    for page in pages:
        for r in page["Reservations"]:
            for i in r["Instances"]:
                tags = {t["Key"]: t["Value"] for t in i.get("Tags", [])}
                found.append({
                    "server_id": i["InstanceId"],
                    "name": tags.get("Name", i["InstanceId"]),
                    "role": tags.get(f"{settings.app_name}:role", "unknown"),
                    "info": tags.get(f"{settings.app_name}:info", ""),
                    "private_ip": i.get("PrivateIpAddress"),
                    "public_ip": i.get("PublicIpAddress"),
                    "security_groups": [g["GroupId"] for g in i.get("SecurityGroups", [])],
                    "instance_profile": (i.get("IamInstanceProfile") or {}).get("Arn", "").split("/")[-1] or None,
                })
    sg_ids = sorted({g for s in found for g in s["security_groups"]})
    groups = {g["GroupId"]: g for g in ec2.describe_security_groups(GroupIds=sg_ids)["SecurityGroups"]} if sg_ids else {}
    for s in found:
        s["inbound_rules"] = [
            {"protocol": p.get("IpProtocol"), "from": p.get("FromPort"), "to": p.get("ToPort"),
             "sources": [x["CidrIp"] for x in p.get("IpRanges", [])] + [x["GroupId"] for x in p.get("UserIdGroupPairs", [])]}
            for g in s["security_groups"] for p in groups.get(g, {}).get("IpPermissions", [])
        ]
        s["reachable_from_internet"] = bool(s["public_ip"]) and any("0.0.0.0/0" in r["sources"] for r in s["inbound_rules"])
        s["role_policies"] = _role_policies(iam, s["instance_profile"]) if s["instance_profile"] else []
    return sorted(found, key=lambda s: s["name"])


def _role_policies(iam, profile_name):
    try:
        profile = iam.get_instance_profile(InstanceProfileName=profile_name)["InstanceProfile"]
        names = []
        for role in profile["Roles"]:
            names += [p["PolicyName"] for p in iam.list_attached_role_policies(RoleName=role["RoleName"])["AttachedPolicies"]]
            names += [f"{n} (inline)" for n in iam.list_role_policies(RoleName=role["RoleName"])["PolicyNames"]]
        return names
    except Exception as e:
        return [f"unknown ({type(e).__name__})"]


# --- Run Command ---

def run(server_ids, script, step, *, approval_id=None, timeout=900):
    """Runs a shell script on servers and waits. Returns {server_id: {status, stdout, stderr}}."""
    check_ids(server_ids)
    ssm = aws.client("ssm", step)
    with hooks.span("aws", "ssm:SendCommand", step=step, servers=list(server_ids), approval_id=approval_id) as sp:
        resp = ssm.send_command(
            InstanceIds=list(server_ids), DocumentName="AWS-RunShellScript", TimeoutSeconds=60,
            Comment=f"{settings.app_name} {step}" + (f" approval {approval_id}" if approval_id else ""),
            Parameters={"commands": [script], "executionTimeout": [str(timeout)]},
        )
        command_id = resp["Command"]["CommandId"]
        sp["command_id"] = command_id
    results, deadline = {}, time.time() + timeout + 120
    while len(results) < len(server_ids) and time.time() < deadline:
        time.sleep(4)
        for sid in server_ids:
            if sid in results:
                continue
            try:
                inv = ssm.get_command_invocation(CommandId=command_id, InstanceId=sid)
            except ssm.exceptions.InvocationDoesNotExist:
                continue
            if inv["Status"] in ("Success", "Failed", "TimedOut", "Cancelled", "Undeliverable", "Terminated"):
                results[sid] = {"status": inv["Status"], "stdout": inv["StandardOutputContent"],
                                "stderr": inv["StandardErrorContent"][-2000:], "command_id": command_id}
    for sid in server_ids:
        results.setdefault(sid, {"status": "TimedOut", "stdout": "", "stderr": "no answer in time", "command_id": command_id})
    return results


def markers(stdout):
    """Lines like '##name value' become {name: value}."""
    out = {}
    for line in stdout.splitlines():
        if line.startswith("##"):
            name, _, value = line[2:].partition(" ")
            out[name] = value.strip()
    return out


# --- Collect: missing security patches ---

def collect_script():
    return "\n".join([
        "echo \"##release $(rpm -q --qf '%{VERSION}' system-release)\"",
        "echo '##updates'",
        f"dnf -q updateinfo list --security --releasever={settings.target_release} 2>/dev/null",
    ])


UPDATE_LINE = re.compile(r"^(ALAS2023\S*)\s+(\w+)/Sec\.\s+(\S+)$")


def parse_updates(stdout):
    """dnf updateinfo lines -> [{advisory_id, severity, packages}] with one entry per advisory."""
    by_id = {}
    for line in stdout.splitlines():
        m = UPDATE_LINE.match(line.strip())
        if not m:
            continue
        advisory_id, severity, nevra = m.groups()
        name = re.sub(r"-(\d+:)?[^-]+-[^-]+$", "", nevra)  # strip version-release.arch
        entry = by_id.setdefault(advisory_id, {"advisory_id": advisory_id, "severity": severity.lower(), "packages": []})
        if name not in entry["packages"]:
            entry["packages"].append(name)
    return sorted(by_id.values(), key=lambda a: a["advisory_id"])


def missing_patches(server_ids, step="collect"):
    results = run(server_ids, collect_script(), step)
    out = {}
    for sid, r in results.items():
        if r["status"] != "Success":
            raise ServerError(f"Could not list patches on {sid}: {r['status']} {r['stderr'][-300:]}")
        out[sid] = {"release": markers(r["stdout"]).get("release"), "advisories": parse_updates(r["stdout"])}
    return out


# --- Patch, verify, undo ---

def patch_script(advisory_ids):
    check_ids(advisory_ids=advisory_ids)
    flags = " ".join(f"--advisory={a}" for a in advisory_ids)
    return "\n".join([
        "set -o pipefail",
        f"dnf -y upgrade-minimal --releasever={settings.target_release} {EXCLUDE} {flags} 2>&1 | tail -40",
        "echo \"##rc $?\"",
        "echo \"##transaction $(dnf -q history list 2>/dev/null | awk '$1 ~ /^[0-9]+$/ {print $1; exit}')\"",
    ])


def verify_script(advisory_ids, role):
    check_ids(advisory_ids=advisory_ids)
    pattern = "|".join(advisory_ids) or "NONE"
    # A kernel is installed next to the old one, not over it, so dnf still lists its advisory as
    # available until the old kernel is removed. Count an advisory as missing only if dnf does not also
    # list it as installed.
    rel = settings.target_release
    lines = [
        f"dnf -q updateinfo list --security --releasever={rel} 2>/dev/null | awk '{{print $1}}' | sort -u > /tmp/available",
        f"dnf -q updateinfo list --security --installed --releasever={rel} 2>/dev/null | awk '{{print $1}}' | sort -u > /tmp/installed",
        f"missing=$(comm -23 /tmp/available /tmp/installed | grep -xE '{pattern}' | xargs)",
        "echo \"##still_missing $missing\"",
        "echo \"##system $(systemctl is-system-running 2>/dev/null)\"",
        "echo \"##failed_units $(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | xargs)\"",
        "dnf -q needs-restarting -r >/dev/null 2>&1; echo \"##reboot_needed $([ $? -eq 1 ] && echo yes || echo no)\"",
    ]
    if role == "web":
        lines += [
            "echo \"##nginx $(systemctl is-active nginx)\"",
            "echo \"##http $(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://localhost/)\"",
        ]
    return "\n".join(lines)


def judge_health(m, role):
    """Code decides healthy or not, from the verify markers. The agent only explains it."""
    problems = []
    if m.get("still_missing"):
        problems.append(f"still missing: {m['still_missing']}")
    if m.get("failed_units"):
        problems.append(f"failed services: {m['failed_units']}")
    if role == "web":
        if m.get("nginx") != "active":
            problems.append(f"nginx is {m.get('nginx')}")
        if m.get("http") != "200":
            problems.append(f"web page answered {m.get('http')}")
    return {"healthy": not problems, "problems": problems, "reboot_needed": m.get("reboot_needed") == "yes"}


def undo_script(transaction_id):
    if not re.fullmatch(r"\d+", str(transaction_id)):
        raise ServerError(f"Not a dnf transaction ID: {transaction_id!r}")
    return f"set -o pipefail\ndnf -y history undo {transaction_id} 2>&1 | tail -30\necho \"##rc $?\""


def to_json(value):
    return json.dumps(value, default=str)
