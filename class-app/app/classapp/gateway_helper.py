"""The gateway's helper: writes agentgateway's config and keeps the real model key fresh.

It runs next to agentgateway in the gateway task (same image as the app, another command):

    python -m classapp.gateway_helper

- The app gets its own gateway key (SSM parameter GATEWAY_APP_KEY_PARAM, made by deploy.sh). The config
  holds only its SHA-256 hash, with the models the app may use and its token budget.
- The real model key is in a file that agentgateway watches. With your own key the helper copies it
  from SSM Parameter Store; with class AI it signs a request with the gateway's AWS role and gets a
  one-hour key, then renews it before the hour is up. The app never sees the real key.

The gateway now holds every key, so it is worth attacking. That is part of the lesson.
"""
import hashlib
import os
import sys
import time
from pathlib import Path

from . import hooks
from .model import KeyProvider
from .settings import Settings

OUT = Path(os.environ.get("GATEWAY_DIR", "/gw"))


def render_config(app_key_hash, upstream_base_url, allowed_models, token_budget, budget_window, otlp_host, key_file, port=4000):
    """agentgateway 1.8 standalone config, as YAML text (JSON is valid YAML, but this is easier to read)."""
    models = "\n".join(f"        - {m!r}" for m in allowed_models)
    tracing = f"""frontendPolicies:
  tracing:
    host: {otlp_host}
    protocol: grpc
    randomSampling: true
    resources:
      service.name: '"agentgateway"'
""" if otlp_host else ""
    return f"""# Written by gateway_helper.py at start. Do not edit by hand in the container.
config:
  database:
    url: sqlite:///tmp/budgets.db  # in the gateway container: a restart resets the budget
{tracing}llm:
  port: {port}
  policies:
    apiKey:
      mode: strict
      keys:
      - keyHash: {app_key_hash}
        metadata:
          name: patchwright-app
        allowedModels:
{models}
        budgets:
        - name: app-tokens
          limit:
            unit: Tokens
            amount: {int(token_budget)}
          window:
            rolling: {budget_window}
          onBudgetExceeded: Block
  models:
  - name: "*"
    provider:
      custom:
        formats:
        - type: completions
    params:
      baseUrl: {upstream_base_url}
      apiKey:
        file: {key_file}
"""


def key_hash(key):
    return "sha256:" + hashlib.sha256(key.encode()).hexdigest()


def _write_private(path, text):
    tmp = path.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)  # atomic, so agentgateway never reads half a key


def main():
    env = os.environ.get
    upstream = Settings(model_key_source=env("UPSTREAM_KEY_SOURCE", "key"), model_key_param=env("UPSTREAM_KEY_PARAM", ""),
                        model_base_url=env("UPSTREAM_BASE_URL", "https://api.openai.com/v1"))
    app_keys = KeyProvider(Settings(model_key_source="key", model_key_param=env("GATEWAY_APP_KEY_PARAM", "")))
    upstream_keys = KeyProvider(upstream)
    OUT.mkdir(parents=True, exist_ok=True)
    key_file = OUT / "upstream-key"

    _write_private(key_file, upstream_keys.get())
    config = render_config(key_hash(app_keys.get()), upstream.model_base_url,
                           [m.strip() for m in env("GATEWAY_ALLOWED_MODELS", "").split(",") if m.strip()],
                           env("GATEWAY_TOKEN_BUDGET", "500000"), env("GATEWAY_BUDGET_WINDOW", "24h"),
                           env("GATEWAY_OTLP_HOST", ""), key_file)
    _write_private(OUT / "config.yaml", config)
    os.chmod(OUT / "config.yaml", 0o644)
    os.chmod(key_file, 0o644)  # agentgateway runs as another user in its own container
    hooks.log("gateway config written", upstream=upstream.model_base_url, key_source=upstream.model_key_source)

    while True:  # renew: class AI keys last an hour; own keys are read again so a new one takes effect
        time.sleep(240)
        try:
            new = upstream_keys.get()
            if new != key_file.read_text():
                _write_private(key_file, new)
                os.chmod(key_file, 0o644)
                hooks.log("gateway model key renewed", key_source=upstream.model_key_source)
        except Exception as e:
            hooks.log("gateway key renewal failed", error=str(e)[:300])


if __name__ == "__main__":
    sys.exit(main())
