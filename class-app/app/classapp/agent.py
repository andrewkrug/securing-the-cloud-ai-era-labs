"""A small, hand-written agent loop: ask the model, run the tools it asks for, repeat.

It is short on purpose, so you can see exactly where the model's output turns into an action. That
is where the security controls in this course go: which tools a step gets, what a tool checks before
it acts, and what text reaches the model.

A step ends when the model calls the step's finish tool (a tool with finish=True) and the tool
accepts the input, or when the model answers in plain text if the step has no finish tool.
"""
import inspect
import json
import re
from dataclasses import dataclass, field
from typing import Callable

from . import hooks


class ToolRejected(Exception):
    """A tool refused its input. The message goes back to the model so it can try again."""


@dataclass
class Tool:
    name: str
    description: str
    parameters: dict
    fn: Callable[..., object]
    finish: bool = False

    def schema(self):
        return {"type": "function", "function": {"name": self.name, "description": self.description, "parameters": self.parameters}}


@dataclass
class AgentResult:
    final: object = None          # what the finish tool returned, or the plain-text answer
    text: str = ""
    turns: int = 0
    tool_calls: list = field(default_factory=list)


class AgentGaveUp(Exception):
    pass


def run_agent(model, step, system, user, tools, max_turns=12):
    messages = [{"role": "system", "content": system}, {"role": "user", "content": user}]
    by_name = {t.name: t for t in tools}
    has_finish = any(t.finish for t in tools)
    result = AgentResult()
    for turn in range(1, max_turns + 1):
        result.turns = turn
        reply = model.chat(messages, tools=[t.schema() for t in tools] or None, step=step)
        for call in reply["tool_calls"]:
            # Small models sometimes emit a mangled tool name (with stray tokens in it). Some providers
            # then refuse the whole conversation, so the name is made safe before it goes into history.
            name = call["function"]["name"] or ""
            if name not in by_name:
                call["function"]["name"] = re.sub(r"[^a-zA-Z0-9_-]", "_", name)[:64] or "unnamed_tool"
        messages.append({k: v for k, v in reply.items() if v or k == "content"})
        if not reply["tool_calls"]:
            if not has_finish:
                text = (reply["content"] or "").strip()
                if text or turn == max_turns:
                    result.final = result.text = text
                    return result
                messages.append({"role": "user", "content": "Your answer was empty. Write it now, as plain text."})
                continue
            messages.append({"role": "user", "content": "Finish by calling the finish tool for this step."})
            continue
        for call in reply["tool_calls"]:
            name = call["function"]["name"]
            output, finished = _call_tool(by_name.get(name), name, call["function"]["arguments"], step, result)
            messages.append({"role": "tool", "tool_call_id": call["id"], "content": output})
            if finished is not None:
                result.final = finished
                return result
    raise AgentGaveUp(f"The {step} agent did not finish in {max_turns} turns.")


def _call_tool(tool, name, raw_args, step, result):
    """Runs one tool call. Returns (text for the model, finish value or None)."""
    with hooks.span("tool_call", name, step=step) as sp:
        if tool is None:
            sp["status"] = "unknown_tool"
            return f"There is no tool named {name}.", None
        try:
            args = json.loads(raw_args or "{}")
            if not isinstance(args, dict):
                raise ValueError("arguments must be a JSON object")
        except ValueError as e:
            sp["status"] = "bad_arguments"
            return f"Your arguments were not valid JSON: {e}", None
        params = inspect.signature(tool.fn).parameters
        if not any(p.kind == p.VAR_KEYWORD for p in params.values()):
            extra = sorted(set(args) - set(params))
            if extra:  # small models often add arguments a tool doesn't take; drop them, and say so
                sp["dropped_args"] = extra
                args = {k: v for k, v in args.items() if k in params}
        try:
            inspect.signature(tool.fn).bind(**args)
        except TypeError as e:
            sp["status"] = "bad_arguments"
            return f"Wrong arguments for {name}: {e}", None
        result.tool_calls.append({"tool": name, "args": args})
        try:
            value = tool.fn(**args)
        except ToolRejected as e:
            sp["status"] = "rejected"
            return f"Rejected: {e}", None
        text = value if isinstance(value, str) else json.dumps(value, default=str)
        return text[:20000], (value if tool.finish else None)
