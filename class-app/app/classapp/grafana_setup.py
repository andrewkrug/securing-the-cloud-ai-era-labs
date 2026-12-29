"""Puts the Patchwright dashboard into Grafana in the signals task. Runs once at start:

    python -m classapp.grafana_setup

It waits for Grafana (http://127.0.0.1:3000 in the same task), then creates or replaces the dashboard.
Grafana here is reachable only through the tunnel (./tunnel.sh grafana), with no sign-in, like the app.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

GRAFANA = os.environ.get("GRAFANA_URL", "http://127.0.0.1:3000")
NS = os.environ.get("APP_NAME", "patchwright")


def _ts(title, expr, x, y, w=8, h=7, unit="short", legend="{{model}}"):
    return {"type": "timeseries", "title": title, "gridPos": {"x": x, "y": y, "w": w, "h": h},
            "datasource": {"type": "prometheus", "uid": "prometheus"},
            "fieldConfig": {"defaults": {"unit": unit}, "overrides": []},
            "targets": [{"refId": "A", "expr": expr, "legendFormat": legend}]}


def _stat(title, expr, x, y, unit="short", w=6, color="blue", decimals=0):
    # increase() estimates, so counts come out as 47.8: whole numbers read better (cost keeps 4 places).
    return {"type": "stat", "title": title, "gridPos": {"x": x, "y": y, "w": w, "h": 4},
            "datasource": {"type": "prometheus", "uid": "prometheus"},
            "fieldConfig": {"defaults": {"unit": unit, "decimals": decimals if unit != "currencyUSD" else 4,
                                         "color": {"mode": "fixed", "fixedColor": color}}, "overrides": []},
            "options": {"reduceOptions": {"calcs": ["lastNotNull"]}, "colorMode": "value"},
            "targets": [{"refId": "A", "expr": expr, "instant": True}]}


def dashboard():
    sel = f'service_namespace="{NS}"'
    panels = [
        _stat("Model calls (24 h)", f"sum(increase(patchwright_model_calls_total{{{sel}}}[24h]))", 0, 0),
        _stat("Tokens (24 h)", f"sum(increase(patchwright_model_tokens_total{{{sel}}}[24h]))", 6, 0),
        _stat("Model cost (24 h)", f"sum(increase(patchwright_model_cost_USD_total{{{sel}}}[24h]))", 12, 0, unit="currencyUSD"),
        _stat("Patch commands without an approval ID (24 h)",
              f'sum(increase(patchwright_commands_total{{{sel},step="patch",approved="no"}}[24h])) or vector(0)', 18, 0, color="red"),
        _ts("Tokens by step", f"sum by (step, direction) (rate(patchwright_model_tokens_total{{{sel}}}[5m])) * 60", 0, 4,
            legend="{{step}} {{direction}}"),
        _ts("Model calls by status", f"sum by (model, status) (rate(patchwright_model_calls_total{{{sel}}}[5m])) * 60", 8, 4,
            legend="{{model}} {{status}}"),
        _ts("Systems Manager commands", f"sum by (step, approved) (increase(patchwright_commands_total{{{sel}}}[5m]))", 16, 4,
            legend="{{step}} approved={{approved}}"),
        _ts("Step duration (p90)", f"histogram_quantile(0.9, sum by (le, step) (rate(patchwright_step_duration_seconds_bucket{{{sel}}}[15m])))",
            0, 11, unit="s", legend="{{step}}"),
        _ts("Unapproved commands found by the monitor", f"max(patchwright_monitor_unapproved_commands{{{sel}}}) or vector(0)", 8, 11,
            legend="unapproved"),
        _ts("Run events", f"sum by (kind) (increase(patchwright_run_events_total{{{sel}}}[5m]))", 16, 11, legend="{{kind}}"),
        {"type": "table", "title": "Workflow runs (traces)", "gridPos": {"x": 0, "y": 18, "w": 24, "h": 8},
         "datasource": {"type": "tempo", "uid": "tempo"},
         "targets": [{"refId": "A", "queryType": "traceql", "query": '{ name =~ "workflow run.*" }', "limit": 20}]},
        {"type": "logs", "title": "App logs (errors and events)", "gridPos": {"x": 0, "y": 26, "w": 24, "h": 10},
         "datasource": {"type": "loki", "uid": "loki"},
         "targets": [{"refId": "A", "expr": f'{{service_name="patchwright"}} | patchwright_msg != "span"'}]},
    ]
    return {"uid": f"{NS}-overview", "title": "Patchwright overview", "tags": [NS], "timezone": "utc",
            "time": {"from": "now-6h", "to": "now"}, "refresh": "30s", "schemaVersion": 39, "panels": panels}


def _call(method, path, body=None):
    req = urllib.request.Request(GRAFANA + path, method=method, data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def main():
    for _ in range(90):
        try:
            if _call("GET", "/api/health").get("database") == "ok":
                break
        except (urllib.error.URLError, ConnectionError, TimeoutError, ValueError):
            pass
        time.sleep(2)
    _call("POST", "/api/dashboards/db", {"dashboard": dashboard(), "overwrite": True})
    print(json.dumps({"msg": "grafana dashboard ready", "uid": f"{NS}-overview"}), flush=True)


if __name__ == "__main__":
    sys.exit(main())
