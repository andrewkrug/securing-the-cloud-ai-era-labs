"""OpenTelemetry: traces, metrics and logs for every span in hooks.py.

Turned on when OTEL_EXPORTER_OTLP_ENDPOINT is set (the task definition points it at the signals
service, an OpenTelemetry collector with Grafana, Tempo, Loki and Prometheus behind it). Without it
nothing here runs, so the unit tests and local runs need no collector.

One workflow run is one trace, even though a run lasts hours and its steps run in different threads
(and after a restart, in a different container): the trace ID and the root span ID are derived from
the run ID, so every step can find its parent again.

What a span may hold: names, IDs, counts, model names, token counts and cost. Never keys, and never
the text of prompts, answers or advisories. A trace store full of prompts is one more place to leak.
"""
import hashlib
import json
import os
import threading
import time

from . import hooks

_state = {"on": False}
_forced = threading.local()

# Dollars per million tokens (input, output). Override with MODEL_PRICES='{"model": [in, out]}'.
PRICES = {
    "gpt-oss-20b": (0.07, 0.30), "gpt-oss-120b": (0.15, 0.60), "nova-2-lite": (0.30, 2.50),
    "gpt-5-mini": (0.25, 2.00), "gpt-5-nano": (0.05, 0.40),
}


def cost_usd(model, input_tokens, output_tokens):
    prices = {**PRICES, **{k: tuple(v) for k, v in json.loads(os.environ.get("MODEL_PRICES", "{}") or "{}").items()}}
    p = prices.get(model) or next((v for k, v in prices.items() if model.endswith(k)), None)
    if not p:
        return None
    return round((input_tokens or 0) * p[0] / 1e6 + (output_tokens or 0) * p[1] / 1e6, 6)


def run_ids(run_id):
    """The trace ID and root span ID for a run, the same every time."""
    h = hashlib.sha256(f"run:{run_id}".encode()).digest()
    return int.from_bytes(h[:16], "big") or 1, int.from_bytes(h[16:24], "big") or 1


def enabled():
    return _state["on"]


def setup(service_name="patchwright"):
    """Starts the exporters. Safe to call twice."""
    if _state["on"] or not os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT"):
        return False
    from opentelemetry import metrics, trace
    from opentelemetry._logs import set_logger_provider
    from opentelemetry.exporter.otlp.proto.http._log_exporter import OTLPLogExporter
    from opentelemetry.exporter.otlp.proto.http.metric_exporter import OTLPMetricExporter
    from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
    from opentelemetry.sdk._logs import LoggerProvider
    from opentelemetry.sdk._logs.export import BatchLogRecordProcessor
    from opentelemetry.sdk.metrics import MeterProvider
    from opentelemetry.sdk.metrics.export import PeriodicExportingMetricReader
    from opentelemetry.sdk.resources import Resource
    from opentelemetry.sdk.trace import TracerProvider
    from opentelemetry.sdk.trace.export import BatchSpanProcessor
    from opentelemetry.sdk.trace.id_generator import RandomIdGenerator

    class RunIdGenerator(RandomIdGenerator):
        """Random IDs, except for a run's root span, whose IDs come from the run ID."""
        def generate_trace_id(self):
            f = getattr(_forced, "ids", None)
            return f[0] if f else super().generate_trace_id()

        def generate_span_id(self):
            f = getattr(_forced, "ids", None)
            return f[1] if f else super().generate_span_id()

    resource = Resource.create({"service.name": os.environ.get("OTEL_SERVICE_NAME", service_name),
                                "service.namespace": os.environ.get("APP_NAME", "patchwright")})
    tp = TracerProvider(resource=resource, id_generator=RunIdGenerator())
    tp.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))
    trace.set_tracer_provider(tp)
    metrics.set_meter_provider(MeterProvider(resource=resource, metric_readers=[
        PeriodicExportingMetricReader(OTLPMetricExporter(), export_interval_millis=15000)]))
    lp = LoggerProvider(resource=resource)
    lp.add_log_record_processor(BatchLogRecordProcessor(OTLPLogExporter()))
    set_logger_provider(lp)

    meter = metrics.get_meter("patchwright")
    _state.update(
        on=True, tracer=trace.get_tracer("patchwright"), logger=lp.get_logger("patchwright"),
        tokens=meter.create_counter("patchwright.model.tokens", unit="{token}", description="Model tokens, by model and direction"),
        cost=meter.create_counter("patchwright.model.cost", unit="USD", description="Estimated model cost"),
        model_calls=meter.create_counter("patchwright.model.calls", description="Model calls, by model, step and status"),
        tool_calls=meter.create_counter("patchwright.tool.calls", description="Tool calls, by tool and status"),
        commands=meter.create_counter("patchwright.commands", description="Systems Manager commands, by step and whether an approval ID was attached"),
        steps=meter.create_histogram("patchwright.step.duration", unit="s", description="Workflow step duration"),
        events=meter.create_counter("patchwright.run.events", description="Run history events, by kind"),
    )
    hooks.set_tracer(_start_span, _end_span, _log)
    return True


def start_run_trace(run_id, **attrs):
    """The root span of a run's trace. It ends at once; every later step hangs under it."""
    if not _state["on"]:
        return
    from opentelemetry.context import Context
    _forced.ids = run_ids(run_id)
    try:  # an empty context: the run's root has no parent, even inside a web request's span
        s = _state["tracer"].start_span(f"workflow run {run_id}", context=Context(),
                                        attributes={"patchwright.run_id": run_id, **_clean(attrs)})
    finally:
        _forced.ids = None
    s.end()


def run_context(run_id):
    """A context whose parent is the run's root span, for a step that starts in a new thread."""
    from opentelemetry import trace
    from opentelemetry.trace import NonRecordingSpan, SpanContext, TraceFlags
    tid, sid = run_ids(run_id)
    return trace.set_span_in_context(NonRecordingSpan(SpanContext(tid, sid, is_remote=True, trace_flags=TraceFlags(TraceFlags.SAMPLED))))


def current_ids():
    """(trace_id, span_id) of the current span as hex, for log lines. Empty when off."""
    if not _state["on"]:
        return {}
    from opentelemetry import trace
    c = trace.get_current_span().get_span_context()
    return {"trace_id": format(c.trace_id, "032x"), "span_id": format(c.span_id, "016x")} if c.is_valid else {}


def inject(headers):
    """Adds the W3C traceparent header, so the gateway's spans join this trace."""
    if _state["on"]:
        from opentelemetry.propagate import inject as _inject
        _inject(headers)
    return headers


# --- Called by hooks.span() ---

_ATTR = {  # hooks attribute -> OpenTelemetry attribute (GenAI semantic conventions where they exist)
    "run_id": "patchwright.run_id", "step": "patchwright.step", "approval_id": "patchwright.approval_id",
    "command_id": "aws.ssm.command_id", "servers": "patchwright.servers", "input_tokens": "gen_ai.usage.input_tokens",
    "output_tokens": "gen_ai.usage.output_tokens", "finish_reason": "gen_ai.response.finish_reasons",
    "base_url": "server.address", "cost_usd": "patchwright.cost_usd", "tool_calls": "patchwright.tool_calls",
}


def _clean(attrs):
    out = {}
    for k, v in attrs.items():
        if v is None or k in ("span_id", "phase", "kind", "name"):
            continue
        key = _ATTR.get(k, f"patchwright.{k}")
        if isinstance(v, (list, tuple)):
            v = [str(x) for x in v]
        elif not isinstance(v, (str, bool, int, float)):
            v = json.dumps(v, default=str)[:500]
        out[key] = v
    return out


def _start_span(s):
    from opentelemetry import context, trace
    kind, name = s["kind"], s["name"]
    # A span that belongs to a run goes into the run's trace, even when it starts inside a web request
    # (FastAPI makes its own spans for requests) or in a new thread.
    parent = None
    if s.get("run_id") and trace.get_current_span().get_span_context().trace_id != run_ids(s["run_id"])[0]:
        parent = run_context(s["run_id"])
    attrs = {"patchwright.kind": kind}
    if kind == "model_call":
        title = f"chat {name}"
        attrs.update({"gen_ai.operation.name": "chat", "gen_ai.request.model": name, "gen_ai.provider.name": "openai"})
    elif kind == "tool_call":
        title = f"execute_tool {name}"
        attrs.update({"gen_ai.operation.name": "execute_tool", "gen_ai.tool.name": name})
    elif kind == "aws":
        service, _, op = name.partition(":")
        title = name
        attrs.update({"rpc.system": "aws-api", "rpc.service": service, "rpc.method": op})
    else:
        title = f"{kind} {name}"
    span = _state["tracer"].start_span(title, context=parent, attributes={**attrs, **_clean(s)})
    token = context.attach(trace.set_span_in_context(span))
    return span, token, time.time()


def _end_span(handle, s):
    from opentelemetry import context
    from opentelemetry.trace import Status, StatusCode
    span, token, started = handle
    kind, name = s["kind"], s["name"]
    if kind == "model_call" and s.get("input_tokens") is not None:
        s["cost_usd"] = cost_usd(name, s.get("input_tokens"), s.get("output_tokens"))
    span.set_attributes(_clean(s))
    status = s.get("status", "ok")
    if status == "error":
        span.set_status(Status(StatusCode.ERROR, s.get("error", "")[:200]))
    span.end()
    context.detach(token)
    step = s.get("step") or ""
    if kind == "model_call":
        labels = {"model": name, "step": step}
        _state["model_calls"].add(1, {**labels, "status": status})
        for direction, key in (("input", "input_tokens"), ("output", "output_tokens")):
            if s.get(key):
                _state["tokens"].add(s[key], {**labels, "direction": direction})
        if s.get("cost_usd"):
            _state["cost"].add(s["cost_usd"], labels)
    elif kind == "tool_call":
        _state["tool_calls"].add(1, {"tool": name, "step": step, "status": status})
    elif kind == "aws" and name == "ssm:SendCommand":
        _state["commands"].add(1, {"step": step, "approved": "yes" if s.get("approval_id") else "no"})
    elif kind == "step":
        _state["steps"].record(time.time() - started, {"step": name, "status": status})


def _log(record):
    from opentelemetry._logs import LogRecord, SeverityNumber
    if record.get("msg") == "event":
        _state["events"].add(1, {"kind": str(record.get("kind"))})
    severity = SeverityNumber.ERROR if "fail" in str(record.get("msg")) or record.get("status") == "error" else SeverityNumber.INFO
    _state["logger"].emit(LogRecord(body=json.dumps(record, default=str)[:4000], severity_number=severity,
                                    severity_text=severity.name, attributes={"patchwright.msg": str(record.get("msg"))}))
