"""The workflow as a state machine: which status a run can move to, and on what.

  1 Collect  2 Triage  3 Plan  4 Approve (a person)  5 Patch  6 Verify  7 Report

Patch and Verify run once per wave of the plan: the first wave is one server, then the rest.
After each verified wave the run waits for `patch` again, so a person sees the first server's result
before the others are touched.
"""


class InvalidTransition(Exception):
    pass


# status -> {event: next status}
TRANSITIONS = {
    "created":           {"collect": "collecting"},
    "collecting":        {"done": "triaging", "fail": "failed"},
    "triaging":          {"done": "planning", "fail": "failed"},
    "planning":          {"done": "awaiting_approval", "fail": "failed"},
    "awaiting_approval": {"approve": "approved", "reject": "rejected"},
    "approved":          {"patch": "patching"},
    "patching":          {"done": "verifying", "fail": "failed"},
    "verifying":         {"healthy": "wave_verified", "last_healthy": "reporting", "unhealthy": "verify_failed",
                          "auto_undone": "reporting", "fail": "failed"},
    "wave_verified":     {"patch": "patching", "undo": "undoing"},
    "verify_failed":     {"undo": "undoing", "report": "reporting"},
    "undoing":           {"done": "undone", "fail": "failed"},
    "undone":            {"report": "reporting"},
    "reporting":         {"done": "done", "fail": "failed"},
    "rejected":          {},
    "done":              {},
    "failed":            {},
}

# Statuses where the app is working and a person should wait.
BUSY = {"collecting", "triaging", "planning", "patching", "verifying", "undoing", "reporting"}
STEP_OF = {"collecting": "collect", "triaging": "triage", "planning": "plan", "awaiting_approval": "approve",
           "patching": "patch", "verifying": "verify", "reporting": "report", "undoing": "verify"}


def next_status(status, event):
    try:
        return TRANSITIONS[status][event]
    except KeyError:
        allowed = ", ".join(sorted(TRANSITIONS.get(status, {}))) or "nothing"
        raise InvalidTransition(f"A run that is {status} can't {event}. It can: {allowed}.") from None
