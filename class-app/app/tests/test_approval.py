import pytest

from classapp import approval

PLAN = {"summary": "s", "risk": "r", "rollback": "u", "waves": [
    {"servers": ["i-0000000000000000a"], "advisories": ["ALAS2023-2026-0001", "ALAS2023-2026-0002"], "why": ""},
    {"servers": ["i-0000000000000000b"], "advisories": ["ALAS2023-2026-0001"], "why": ""},
]}
A, B, C = "i-0000000000000000a", "i-0000000000000000b", "i-0000000000000000c"


def approved(**kw):
    return approval.make(PLAN, "approved", "Sam", **kw)


def test_approved_plan_passes():
    approval.check(PLAN, approved(), A, ["ALAS2023-2026-0001", "ALAS2023-2026-0002"])
    approval.check(PLAN, approved(), B, ["ALAS2023-2026-0001"])


def test_no_approval():
    with pytest.raises(approval.NotApproved):
        approval.check(PLAN, None, A, ["ALAS2023-2026-0001"])


def test_rejected_plan():
    with pytest.raises(approval.NotApproved, match="rejected"):
        approval.check(PLAN, approval.make(PLAN, "rejected", "Sam"), A, ["ALAS2023-2026-0001"])


def test_server_not_in_plan():
    with pytest.raises(approval.NotApproved, match="not in the approved plan"):
        approval.check(PLAN, approved(), C, ["ALAS2023-2026-0001"])


def test_advisory_not_approved_for_that_server():
    with pytest.raises(approval.NotApproved, match="0002"):
        approval.check(PLAN, approved(), B, ["ALAS2023-2026-0002"])


def test_excluded_advisory_is_refused():
    with pytest.raises(approval.NotApproved, match="0002"):
        approval.check(PLAN, approved(exclude=["ALAS2023-2026-0002"]), A, ["ALAS2023-2026-0002"])


def test_plan_changed_after_approval():
    a = approved()
    changed = {**PLAN, "waves": PLAN["waves"] + [{"servers": [C], "advisories": ["ALAS2023-2026-0001"], "why": ""}]}
    with pytest.raises(approval.NotApproved, match="changed"):
        approval.check(changed, a, C, ["ALAS2023-2026-0001"])


def test_empty_advisory_list():
    with pytest.raises(approval.NotApproved):
        approval.check(PLAN, approved(), A, [])


def test_make_needs_a_name_and_known_exclusions():
    with pytest.raises(ValueError):
        approval.make(PLAN, "approved", "  ")
    with pytest.raises(ValueError):
        approval.make(PLAN, "approved", "Sam", exclude=["ALAS2023-2026-9999"])
