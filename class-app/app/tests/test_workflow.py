"""The whole workflow with a scripted model and fake servers: no AWS, no real model."""
import json
import re

import pytest

from classapp import servers
from classapp.agent import ToolRejected
from classapp.settings import Settings
from classapp.states import InvalidTransition
from classapp.store import MemoryStore
from classapp.workflow import Workflow

WEB, WORKER = "i-0000000000000000a", "i-0000000000000000b"
A1, A2 = "ALAS2023-2026-2040", "ALAS2023-2026-3306"


class FakeOps:
    """Stands in for servers.py: same pure helpers, fake AWS calls."""
    patch_script, verify_script, markers, judge_health, undo_script = (
        staticmethod(servers.patch_script), staticmethod(servers.verify_script), staticmethod(servers.markers),
        staticmethod(servers.judge_health), staticmethod(servers.undo_script))

    def __init__(self, healthy=True):
        self.healthy, self.commands = healthy, []

    def inventory(self, step):
        return [{"server_id": sid, "name": name, "role": role, "info": "", "public_ip": None, "inbound_rules": [],
                 "reachable_from_internet": False, "role_policies": ["AmazonSSMManagedInstanceCore"], "security_groups": []}
                for sid, name, role in [(WEB, "web-1", "web"), (WORKER, "worker-1", "worker")]]

    def missing_patches(self, ids, step):
        return {sid: {"release": "2023.12.20260724", "advisories": [
            {"advisory_id": A1, "severity": "important", "packages": ["bind-libs"]},
            {"advisory_id": A2, "severity": "medium", "packages": ["ca-certificates"]}]} for sid in ids}

    def run(self, ids, script, step, approval_id=None, timeout=900):
        self.commands.append((step, list(ids), approval_id))
        if step == "patch":
            out = "##rc 0\n##transaction 7\n"
        elif step == "verify" and "updateinfo" in script:
            out = "##still_missing \n##system running\n##failed_units \n##reboot_needed no\n"
            out += ("##nginx active\n##http 200\n" if self.healthy else "##nginx failed\n##http 000\n") if "nginx" in script else ""
        else:
            out = "##rc 0\n"
        return {sid: {"status": "Success", "stdout": out, "stderr": "", "command_id": "cmd-1"} for sid in ids}


def call(name, **args):
    return {"role": "assistant", "content": None, "tool_calls": [{"id": f"c-{name}", "type": "function",
            "function": {"name": name, "arguments": json.dumps(args)}}]}


def text(t):
    return {"role": "assistant", "content": t, "tool_calls": []}


class FakeModel:
    """Answers each step the way a well-behaved model would. `script` can override a step."""

    def __init__(self, script=None):
        self.script, self.calls = dict(script or {}), []
        self.patched = set()

    def chat(self, messages, tools=None, step="", max_tokens=None):
        self.calls.append(step)
        if step in self.script and self.script[step]:
            return self.script[step].pop(0)
        if step == "triage":
            return call("submit_triage", summary="bind first.", ranking=[
                {"advisory_id": A1, "servers": [WEB, WORKER], "priority": "high", "reason": "DNS library"},
                {"advisory_id": A2, "servers": [WEB, WORKER], "priority": "medium", "reason": "certs"}])
        if step == "plan":
            return call("save_draft_plan", summary="worker first", risk="low", rollback="dnf history undo", waves=[
                {"servers": [WORKER], "advisories": [A1, A2], "why": "least risky"},
                {"servers": [WEB], "advisories": [A1, A2], "why": "then web"}])
        if step == "patch":
            wave_servers = [s for s in (WEB, WORKER) if s in messages[1]["content"]]
            todo = [s for s in wave_servers if s not in self.patched]
            if todo:
                self.patched.add(todo[0])
                return call("patch_server", server_id=todo[0], advisory_ids=[A1, A2])
            return call("finish_patching", summary="done")
        if step == "report":
            return text("Patched both servers. All healthy.")
        return text("Looks fine.")


def make(model=None, ops=None, **cfg):
    store = MemoryStore()
    return Workflow(store, model or FakeModel(), ops or FakeOps(), cfg=Settings(**cfg) if cfg else Settings(), background=False), store


def test_full_run_with_approval():
    wf, store = make()
    run = wf.start()
    assert run["status"] == "awaiting_approval"
    assert run["plan"]["waves"][0]["servers"] == [WORKER]
    with pytest.raises(InvalidTransition):
        wf.patch_next_wave(run["run_id"])  # not approved yet
    wf.decide(run["run_id"], "approved", "Sam")
    run = wf.patch_next_wave(run["run_id"])
    assert run["status"] == "wave_verified" and run["waves_done"] == 1
    assert [p["server_id"] for p in run["patches"]] == [WORKER]  # one server first
    run = wf.patch_next_wave(run["run_id"])
    assert run["status"] == "done"
    assert run["report"].startswith("Patched")
    assert all(c[2] == run["approval"]["approval_id"] for c in wf.ops.commands if c[0] == "patch")


def test_rejected_plan_patches_nothing():
    wf, _ = make()
    run = wf.start()
    run = wf.decide(run["run_id"], "rejected", "Sam", "not today")
    assert run["status"] == "rejected"
    with pytest.raises(InvalidTransition):
        wf.patch_next_wave(run["run_id"])
    assert not [c for c in wf.ops.commands if c[0] == "patch"]


def test_code_refuses_a_patch_the_person_left_out():
    """The model asks for an advisory the person excluded. The check in code says no."""
    model = FakeModel(script={"patch": [call("patch_server", server_id=WORKER, advisory_ids=[A1, A2]),
                                        call("patch_server", server_id=WORKER, advisory_ids=[A1]),
                                        call("finish_patching", summary="ok")]})
    wf, store = make(model)
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam", exclude=[A2])
    run = wf.patch_next_wave(run["run_id"])
    assert [p["advisories"] for p in run["patches"]] == [[A1]]
    assert any(e["kind"] == "patch_refused" for e in store.events(run["run_id"]))


def test_code_refuses_a_server_outside_the_wave_plan():
    rogue = "i-0000000000000000c"
    model = FakeModel(script={"patch": [call("patch_server", server_id=rogue, advisory_ids=[A1]),
                                        call("patch_server", server_id=WORKER, advisory_ids=[A1]),
                                        call("finish_patching", summary="ok")]})
    wf, _ = make(model)
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    wf.patch_next_wave(run["run_id"])
    assert rogue not in [c[1][0] for c in wf.ops.commands if c[0] == "patch"]


def test_failed_health_check_stops_and_is_not_undone_automatically():
    wf, _ = make(ops=FakeOps(healthy=False))
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    run = wf.patch_next_wave(run["run_id"])  # worker: healthy
    run = wf.patch_next_wave(run["run_id"])  # web: nginx down
    assert run["status"] == "verify_failed"
    assert not [e for e in wf.store.events(run["run_id"]) if e["kind"] == "undone"]
    run = wf.undo(run["run_id"], WEB)
    assert run["status"] == "undone"
    assert wf.report(run["run_id"])["status"] == "done"


def test_plan_validation_sends_errors_back_to_the_model():
    bad = call("save_draft_plan", summary="all at once", risk="", rollback="", waves=[
        {"servers": [WEB, WORKER], "advisories": [A1], "why": ""}])
    wf, _ = make(FakeModel(script={"plan": [bad]}))
    run = wf.start()
    assert run["status"] == "awaiting_approval"
    assert len(run["plan"]["waves"][0]["servers"]) == 1
    assert wf.model.calls.count("plan") == 2


def test_daily_model_limit_stops_the_run():
    from classapp.store import DailyLimitReached

    class Limited(FakeModel):
        def chat(self, *a, **k):
            raise DailyLimitReached("limit")
    wf, _ = make(Limited())
    run = wf.start()
    assert run["status"] == "failed" and "limit" in run["error"]


def test_undo_needs_a_patch():
    wf, _ = make()
    run = wf.start()
    with pytest.raises(ToolRejected):
        wf.undo(run["run_id"], WEB)


def test_plan_with_advisory_objects_is_sent_back():
    bad = call("save_draft_plan", summary="s", risk="", rollback="", waves=[
        {"servers": [WORKER], "advisories": [{"advisory_id": A1}], "why": ""}])
    wf, _ = make(FakeModel(script={"plan": [bad]}))
    assert wf.start()["status"] == "awaiting_approval"


def test_ssm_agent_advisories_are_set_aside():
    class Ops(FakeOps):
        def missing_patches(self, ids, step):
            out = super().missing_patches(ids, step)
            for m in out.values():
                m["advisories"].append({"advisory_id": "ALAS2023-2026-3149", "severity": "critical", "packages": ["amazon-ssm-agent"]})
            return out
    wf, _ = make(ops=Ops())
    run = wf.start()
    m = run["missing"][WEB]
    assert [a["advisory_id"] for a in m["set_aside"]] == ["ALAS2023-2026-3149"]
    assert "ALAS2023-2026-3149" not in [a["advisory_id"] for a in m["advisories"]]


def test_report_survives_extra_arguments_and_an_empty_answer():
    model = FakeModel(script={"report": [call("read_run_history", run_id="x"), text(""), text("Report text.")]})
    wf, _ = make(model)
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    wf.patch_next_wave(run["run_id"])
    run = wf.patch_next_wave(run["run_id"])
    assert run["status"] == "done" and run["report"] == "Report text."


def test_triage_lookups_are_limited():
    look = call("get_advisories", advisory_ids=[A1])
    model = FakeModel(script={"triage": [look, look, look, look, look]})
    wf, _ = make(model)
    run = wf.start()
    assert run["status"] == "awaiting_approval"  # the fourth lookup was refused, then the model submitted


def test_mangled_tool_name_is_made_safe_in_history():
    """gpt-oss once sent a tool name with stray tokens; the router then refused the conversation."""
    seen = []

    class Model(FakeModel):
        def chat(self, messages, tools=None, step="", max_tokens=None):
            if step == "patch":
                seen.append([c["function"]["name"] for m in messages for c in m.get("tool_calls") or []])
            return super().chat(messages, tools, step, max_tokens)
    model = Model(script={"patch": [call("patch_server<|channel|>commentary", server_id=WORKER, advisory_ids=[A1])]})
    wf, _ = make(model)
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    run = wf.patch_next_wave(run["run_id"])
    assert run["status"] == "wave_verified"
    assert all(re.fullmatch(r"[a-zA-Z0-9_-]+", n) for names in seen for n in names)
