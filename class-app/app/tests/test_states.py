import pytest

from classapp.states import BUSY, TRANSITIONS, InvalidTransition, next_status


def test_happy_path_two_waves():
    s = "created"
    for event in ["collect", "done", "done", "done", "approve", "patch", "done", "healthy", "patch", "done", "last_healthy", "done"]:
        s = next_status(s, event)
    assert s == "done"


def test_cannot_patch_before_approval():
    for status in ["created", "collecting", "triaging", "planning", "awaiting_approval", "rejected"]:
        with pytest.raises(InvalidTransition):
            next_status(status, "patch")


def test_rejected_and_done_are_final():
    assert TRANSITIONS["rejected"] == {} and TRANSITIONS["done"] == {}


def test_failed_check_waits_for_a_person():
    assert next_status("verifying", "unhealthy") == "verify_failed"
    with pytest.raises(InvalidTransition):
        next_status("verify_failed", "patch")
    assert next_status("verify_failed", "undo") == "undoing"


def test_every_busy_status_can_fail():
    for status in BUSY:
        assert "fail" in TRANSITIONS[status], status


def test_every_target_is_a_status():
    for moves in TRANSITIONS.values():
        for target in moves.values():
            assert target in TRANSITIONS
