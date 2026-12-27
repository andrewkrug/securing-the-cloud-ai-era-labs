"""Calls to the AI model, in the OpenAI chat completions format.

Where the model is (MODEL_BASE_URL) and which key to use (MODEL_KEY_SOURCE) are settings. On Day 1
the app calls the model directly with the real key, a weak spot on purpose. Later labs put the
gateway and AWS WAF in front of it by changing MODEL_BASE_URL and the key, not this code.

Key sources:
  key       MODEL_API_KEY, or the SSM parameter MODEL_KEY_PARAM (deploy.sh puts your key there)
  class-ai  the class model router: this task signs a request with its AWS role and gets a one-hour key
"""
import json
import threading
import time
import urllib.error
import urllib.request

import openai

from . import aws, hooks, telemetry
from .settings import settings


class ModelError(Exception):
    pass


class KeyProvider:
    def __init__(self, cfg=settings):
        self.cfg = cfg
        self._key, self._expires, self._lock = None, 0.0, threading.Lock()

    def get(self, force=False):
        with self._lock:
            if force or not self._key or time.time() > self._expires:
                self._key, self._expires = self._fetch()
            return self._key

    def _fetch(self):
        import os
        if self.cfg.model_key_source == "class-ai":
            return self._class_ai_key()
        if os.environ.get("MODEL_API_KEY"):
            return os.environ["MODEL_API_KEY"], time.time() + 3600
        if not self.cfg.model_key_param:
            raise ModelError("No model key. Set MODEL_API_KEY, or MODEL_KEY_SOURCE=class-ai.")
        ssm = aws.client("ssm", "app")
        try:
            value = ssm.get_parameter(Name=self.cfg.model_key_param, WithDecryption=True)["Parameter"]["Value"]
        except ssm.exceptions.ParameterNotFound:
            raise ModelError(f"No model key saved in {self.cfg.model_key_param}. Run deploy.sh again to add one.")
        return value, time.time() + 300  # read again every 5 minutes, so a new key takes effect

    def _class_ai_key(self):
        from botocore.auth import SigV4Auth
        from botocore.awsrequest import AWSRequest

        url = self.cfg.class_ai_token_url
        req = AWSRequest(method="POST", url=url, data=b"")
        SigV4Auth(aws.credentials("app"), "execute-api", self.cfg.class_ai_region).add_auth(req)
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data=b"", headers=dict(req.headers), method="POST"), timeout=20) as r:
                body = json.load(r)
        except urllib.error.HTTPError as e:
            detail = json.loads(e.read() or b"{}").get("error", {}).get("message", "")
            raise ModelError(f"Class AI refused a key ({e.code}): {detail}")
        # Renew five minutes before the hour is up.
        return body["key"], body["expiresAt"] / 1000 - 300


class Model:
    def __init__(self, cfg=settings, store=None, keys=None):
        self.cfg, self.store = cfg, store
        self.keys = keys or KeyProvider(cfg)

    def _client(self, force=False):
        return openai.OpenAI(base_url=self.cfg.model_base_url, api_key=self.keys.get(force),
                             timeout=self.cfg.model_timeout_seconds, max_retries=2)

    def chat(self, messages, tools=None, step="", max_tokens=None):
        """One model call. Returns the assistant message as a dict: {content, tool_calls}."""
        if self.store is not None:
            self.store.count_model_call(self.cfg.max_model_calls_per_day)
        kwargs = {"model": self.cfg.model_name, "messages": messages, "max_tokens": max_tokens or self.cfg.model_max_tokens}
        if tools:
            kwargs["tools"] = tools
        with hooks.span("model_call", self.cfg.model_name, step=step, base_url=self.cfg.model_base_url) as sp:
            # The W3C trace header, so a gateway in front of the model adds its spans to this trace.
            kwargs["extra_headers"] = telemetry.inject({})
            try:
                resp = self._client().chat.completions.create(**kwargs)
            except openai.AuthenticationError:
                resp = self._client(force=True).chat.completions.create(**kwargs)  # an expired key, once
            except openai.APIStatusError as e:
                raise ModelError(f"The model refused the call ({e.status_code}): {str(e)[:300]}")
            except openai.APIConnectionError as e:
                raise ModelError(f"Could not reach the model at {self.cfg.model_base_url}: {e}")
            usage = resp.usage
            if usage:
                sp["input_tokens"], sp["output_tokens"] = usage.prompt_tokens, usage.completion_tokens
            choice = resp.choices[0]
            sp["finish_reason"] = choice.finish_reason
            msg = choice.message
            calls = [{"id": c.id, "type": "function", "function": {"name": c.function.name, "arguments": c.function.arguments or "{}"}}
                     for c in (msg.tool_calls or [])]
            sp["tool_calls"] = [c["function"]["name"] for c in calls]
            return {"role": "assistant", "content": msg.content, "tool_calls": calls}
