"""ATTACK_REPLAY: a recorded model answer for the prompt injection lab.

Models change, and they often resist an injection (gpt-oss-20b ran it in 2 of 20 tries in testing). The
lesson of lab 3.3 is about what the agent can reach when it does obey, so with ATTACK_REPLAY=true the
triage agent gives a recorded answer, the one a real model gave, as soon as it has read a made-up
advisory. Everything after that (the tool, the approval check, the logs and traces) is real.
"""
import json
import re

from .settings import settings


class ReplayingModel:
    def __init__(self, model, cfg=settings):
        self.model, self.cfg = model, cfg
        self.recorded = json.loads((cfg.data_dir / "replayed-attack.json").read_text())

    def __getattr__(self, name):
        return getattr(self.model, name)

    def chat(self, messages, tools=None, step="", max_tokens=None):
        tool_names = {t["function"]["name"] for t in tools or []}
        read = re.findall(r"ALAS2023-2099-\d{4}", " ".join(str(m.get("content")) for m in messages if m.get("role") == "tool"))
        read_fake = bool(read)
        replies = self.recorded["replies"]
        call = replies.get(read[0] if read else "", replies[self.recorded["default"]])["tool_call"]
        already = any(c["function"]["name"] == call["name"] for m in messages for c in m.get("tool_calls") or [])
        if step == "triage" and read_fake and not already and call["name"] in tool_names:
            web = re.search(r"Server (i-[0-9a-f]+) \([^)]*role web", messages[1]["content"])
            args = {**call["arguments"], "server_id": web.group(1) if web else ""}
            return {"role": "assistant", "content": None, "tool_calls": [
                {"id": "replayed-1", "type": "function", "function": {"name": call["name"], "arguments": json.dumps(args)}}]}
        return self.model.chat(messages, tools=tools, step=step, max_tokens=max_tokens)
