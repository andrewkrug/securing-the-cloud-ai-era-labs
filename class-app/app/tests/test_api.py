"""The web page and API, with the fake workflow from test_workflow."""
from fastapi.testclient import TestClient

from classapp import api
from test_workflow import WORKER, make


def client():
    wf, _ = make()
    api._state["wf"] = wf
    return TestClient(api.app), wf


def test_approve_on_the_web_page():
    c, wf = client()
    run = c.post("/api/runs").json()
    page = c.get(f"/runs/{run['run_id']}")
    assert page.status_code == 200 and "Approve plan" in page.text and "insecure on purpose" in page.text
    r = c.post(f"/runs/{run['run_id']}/decide", data={"decision": "approve", "by": "Ana", "note": "ok"}, follow_redirects=False)
    assert r.status_code == 303
    assert wf.store.get_run(run["run_id"])["approval"]["by"] == "Ana"
    assert "Patch wave 1 of 2" in c.get(f"/runs/{run['run_id']}").text


def test_web_page_can_leave_an_advisory_out():
    c, wf = client()
    run = c.post("/api/runs").json()
    c.post(f"/runs/{run['run_id']}/decide", data={"decision": "approve", "by": "Ana", "exclude": ["ALAS2023-2026-3306"]})
    assert wf.store.get_run(run["run_id"])["approval"]["exclude"] == ["ALAS2023-2026-3306"]


def test_web_decision_needs_a_name():
    c, wf = client()
    run = c.post("/api/runs").json()
    r = c.post(f"/runs/{run['run_id']}/decide", data={"decision": "approve", "by": ""}, follow_redirects=True)
    assert "Say who is deciding" in r.text
    assert wf.store.get_run(run["run_id"])["status"] == "awaiting_approval"


def test_api_flow_and_errors():
    c, _ = client()
    run = c.post("/api/runs").json()
    assert c.post(f"/api/runs/{run['run_id']}/patch").status_code == 409  # not approved
    assert c.post(f"/api/runs/{run['run_id']}/approve", json={"by": "Sam"}).json()["status"] == "approved"
    assert c.post(f"/api/runs/{run['run_id']}/patch").json()["patches"][0]["server_id"] == WORKER
    assert c.get("/api/runs/nope").status_code == 404
    assert "model_api_key" not in str(c.get("/api/settings").json()).lower()
    assert c.get("/").status_code == 200
