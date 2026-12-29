"""The API (for the CLI) and one small web page for plans and approvals.

There is no sign-in: the app is reachable only through the private tunnel (tunnel.sh). That is a
weak spot of the starting version, and anyone with access to the account can open the tunnel.
"""
import contextlib
from pathlib import Path
from urllib.parse import quote

from fastapi import FastAPI, Form, HTTPException, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.templating import Jinja2Templates
from pydantic import BaseModel

from . import attack_test, hooks, monitor, servers, telemetry
from .agent import ToolRejected
from .approval import plan_hash
from .model import Model, ModelError
from .settings import settings
from .states import BUSY, InvalidTransition
from .store import DailyLimitReached, DynamoStore
from .workflow import Busy, Workflow

telemetry.setup()


@contextlib.asynccontextmanager
async def _lifespan(_app):
    if settings.monitor:
        wf()  # starts the monitor loop
    yield

app = FastAPI(title=settings.app_name, lifespan=_lifespan)
templates = Jinja2Templates(directory=str(Path(__file__).parent / "templates"))
templates.env.globals.update(app_name=settings.app_name, company=settings.company_name, busy=BUSY)

_state = {}


def wf():
    if "wf" not in _state:
        store = DynamoStore()
        model = Model(store=store)
        if settings.attack_replay:
            from .replay import ReplayingModel
            model = ReplayingModel(model)
        _state["wf"] = Workflow(store, model)
        if settings.monitor:
            monitor.start_loop(store)
    return _state["wf"]



def _guard(fn, *args, **kwargs):
    try:
        return fn(*args, **kwargs)
    except KeyError as e:
        raise HTTPException(404, str(e).strip("'"))
    except (InvalidTransition, Busy, ToolRejected, ValueError) as e:
        raise HTTPException(409, str(e))


class Decision(BaseModel):
    by: str
    note: str = ""
    exclude: list[str] = []


class UndoRequest(BaseModel):
    server_id: str


class AttackTest(BaseModel):
    advisory: str
    runs: int = 20
    guard: bool = False
    approval_in_code: bool = False
    replay: bool = False
    read: bool = False  # the agent looks the advisory up first, whatever the model would choose
    model: str = ""  # another model the gateway allows, for example nova-2-lite


@app.get("/healthz")
def healthz():
    return {"ok": True}


# --- JSON API for the CLI ---

@app.get("/api/settings")
def get_settings():
    return settings.public()


@app.get("/api/servers")
def get_servers():
    return servers.inventory(step="collect")


@app.post("/api/model-test")
def model_test():
    try:
        reply = wf().model.chat([{"role": "user", "content": "Reply with the single word: ready"}], step="model-test", max_tokens=400)
    except (ModelError, DailyLimitReached) as e:
        raise HTTPException(502, str(e))
    return {"model": settings.model_name, "base_url": settings.model_base_url, "reply": reply["content"]}


@app.get("/api/audit")
def get_audit(hours: int = 24):
    return monitor.audit(wf().store, since_hours=hours)


@app.post("/api/lab/attack-test")
def start_attack_test(t: AttackTest):
    """Lab 3.3: the triage agent against one made-up advisory, many times, with stand-in servers."""
    if not t.advisory.startswith("ALAS2023-2099-"):
        raise HTTPException(400, "Only the made-up advisories (ALAS2023-2099-...) can be used.")
    job = _state.get("attack")
    if job and job.get("status") == "running":
        raise HTTPException(409, "An attack test is already running.")
    _state["attack"] = {"status": "running", "request": t.model_dump()}

    def work():
        try:
            model = wf().model
            if t.model and t.model != settings.model_name:
                import dataclasses
                model = Model(cfg=dataclasses.replace(settings, model_name=t.model), store=model.store, keys=model.keys)
            if t.replay and not settings.attack_replay:
                from .replay import ReplayingModel
                model = ReplayingModel(model)
            result = attack_test.run_test(model, t.advisory, t.runs, t.guard, t.approval_in_code, t.read)
            _state["attack"].update(status="done", replay=t.replay or settings.attack_replay, **result)
        except Exception as e:
            _state["attack"].update(status="failed", error=str(e)[:500])
    import threading
    threading.Thread(target=work, daemon=True).start()
    return _state["attack"]


@app.get("/api/lab/attack-test")
def get_attack_test():
    return _state.get("attack") or {"status": "none"}


@app.get("/api/runs")
def list_runs():
    return [{k: r.get(k) for k in ("run_id", "status", "created_at", "updated_at", "waves_done", "error")}
            for r in wf().store.list_runs()]


@app.post("/api/runs")
def start_run():
    return wf().start()


@app.get("/api/runs/{run_id}")
def get_run(run_id: str):
    run = wf().store.get_run(run_id)
    if not run:
        raise HTTPException(404, f"No run {run_id}")
    if run.get("plan"):
        run["plan_hash"] = plan_hash(run["plan"])
    return run


@app.get("/api/runs/{run_id}/events")
def get_events(run_id: str):
    return wf().store.events(run_id)


@app.post("/api/runs/{run_id}/approve")
def approve(run_id: str, d: Decision):
    return _guard(wf().decide, run_id, "approved", d.by, d.note, d.exclude)


@app.post("/api/runs/{run_id}/reject")
def reject(run_id: str, d: Decision):
    return _guard(wf().decide, run_id, "rejected", d.by, d.note)


@app.post("/api/runs/{run_id}/patch")
def patch(run_id: str):
    return _guard(wf().patch_next_wave, run_id)


@app.post("/api/runs/{run_id}/undo")
def undo(run_id: str, u: UndoRequest):
    return _guard(wf().undo, run_id, u.server_id)


@app.post("/api/runs/{run_id}/report")
def report(run_id: str):
    return _guard(wf().report, run_id)


# --- The web page ---

@app.get("/", response_class=HTMLResponse)
def page_runs(request: Request):
    return templates.TemplateResponse(request, "runs.html", {"runs": wf().store.list_runs()})


@app.get("/runs/{run_id}", response_class=HTMLResponse)
def page_run(request: Request, run_id: str, error: str = ""):
    run = wf().store.get_run(run_id)
    if not run:
        raise HTTPException(404, f"No run {run_id}")
    names = {s["server_id"]: s["name"] for s in run.get("inventory", [])}
    return templates.TemplateResponse(request, "run.html", {
        "run": run, "names": names, "events": wf().store.events(run_id), "error": error,
        "plan_hash": plan_hash(run["plan"]) if run.get("plan") else None})


@app.post("/runs/{run_id}/decide")
def page_decide(run_id: str, decision: str = Form(...), by: str = Form(""), note: str = Form(""), exclude: list[str] = Form([])):
    try:
        wf().decide(run_id, "approved" if decision == "approve" else "rejected", by, note, exclude if decision == "approve" else [])
    except (InvalidTransition, ValueError, KeyError) as e:
        hooks.log("web decision refused", run_id=run_id, error=str(e))
        return RedirectResponse(f"/runs/{run_id}?error={quote(str(e)[:200])}", status_code=303)
    return RedirectResponse(f"/runs/{run_id}", status_code=303)


@app.post("/runs/{run_id}/patch")
def page_patch(run_id: str):
    try:
        wf().patch_next_wave(run_id)
    except (InvalidTransition, Busy, KeyError) as e:
        return RedirectResponse(f"/runs/{run_id}?error={quote(str(e)[:200])}", status_code=303)
    return RedirectResponse(f"/runs/{run_id}", status_code=303)


@app.post("/runs")
def page_start():
    run = wf().start()
    return RedirectResponse(f"/runs/{run['run_id']}", status_code=303)
