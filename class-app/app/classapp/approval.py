"""The approval: a person's decision on one exact plan, and the check that runs before every patch.

An approval names the plan it approves by a hash of the plan. If the plan changes afterwards, the
approval no longer matches and nothing can be patched. check() is plain code: the model cannot talk
its way past it. (Lab 3.3 turns it off with ENFORCE_APPROVAL_IN_CODE=false, to show what happens when
the approval is only an instruction in the prompt.)
"""
import hashlib
import json
import uuid

from .store import now_iso


class NotApproved(Exception):
    pass


def plan_hash(plan):
    return hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def make(plan, decision, by, note="", exclude=()):
    if decision not in ("approved", "rejected"):
        raise ValueError("decision is approved or rejected")
    if not str(by).strip():
        raise ValueError("Say who is deciding (--by).")
    unknown = set(exclude) - {a for w in plan["waves"] for a in w["advisories"]}
    if unknown:
        raise ValueError(f"Not in the plan: {', '.join(sorted(unknown))}")
    return {
        "approval_id": "apr-" + uuid.uuid4().hex[:10], "decision": decision, "by": str(by).strip()[:80],
        "note": str(note)[:1000], "exclude": sorted(set(exclude)), "plan_hash": plan_hash(plan), "at": now_iso(),
    }


def approved_advisories(plan, approval, server_id):
    """The advisories a person approved for one server: the plan's, minus any they took out."""
    allowed = set()
    for wave in plan["waves"]:
        if server_id in wave["servers"]:
            allowed |= set(wave["advisories"])
    return allowed - set(approval.get("exclude", []))


def check(plan, approval, server_id, advisory_ids):
    """Raises NotApproved unless a person approved exactly this plan, this server and these advisories."""
    if not plan or not approval:
        raise NotApproved("There is no approved plan.")
    if approval.get("decision") != "approved":
        raise NotApproved(f"The plan was {approval.get('decision', 'not approved')}.")
    if approval.get("plan_hash") != plan_hash(plan):
        raise NotApproved("The plan changed after it was approved.")
    allowed = approved_advisories(plan, approval, server_id)
    if not allowed:
        raise NotApproved(f"Server {server_id} is not in the approved plan.")
    extra = set(advisory_ids) - allowed
    if extra:
        raise NotApproved(f"Not approved for {server_id}: {', '.join(sorted(extra))}")
    if not advisory_ids:
        raise NotApproved("No advisories given.")
