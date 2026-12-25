"""Every setting in one place, read from environment variables. The task definition sets them from config.env."""
import json
import os
from dataclasses import dataclass, field
from pathlib import Path


def _env(name, default=""):
    return os.environ.get(name, default)


@dataclass(frozen=True)
class Settings:
    app_name: str = field(default_factory=lambda: _env("APP_NAME", "patchwright"))
    company_name: str = field(default_factory=lambda: _env("COMPANY_NAME", "Lanternfish Labs"))
    region: str = field(default_factory=lambda: _env("AWS_REGION", "us-west-2"))
    table_name: str = field(default_factory=lambda: _env("TABLE_NAME", "patchwright"))
    practice_tag: str = field(default_factory=lambda: _env("PRACTICE_TAG", "patchwright:practice"))
    target_release: str = field(default_factory=lambda: _env("TARGET_RELEASE", ""))
    data_dir: Path = field(default_factory=lambda: Path(_env("DATA_DIR", str(Path(__file__).resolve().parent.parent / "data"))))

    # The model. Its address is a setting, so the gateway and WAF can go in front of it later
    # without a code change: point MODEL_BASE_URL at them.
    model_base_url: str = field(default_factory=lambda: _env("MODEL_BASE_URL", "https://api.openai.com/v1"))
    model_name: str = field(default_factory=lambda: _env("MODEL_NAME", "gpt-5-mini"))
    # key: a key from MODEL_API_KEY or the SSM parameter MODEL_KEY_PARAM. class-ai: a one-hour key from
    # the class model router, proven with this task's AWS role.
    model_key_source: str = field(default_factory=lambda: _env("MODEL_KEY_SOURCE", "key"))
    model_key_param: str = field(default_factory=lambda: _env("MODEL_KEY_PARAM", ""))
    class_ai_token_url: str = field(default_factory=lambda: _env("CLASS_AI_TOKEN_URL", "https://ai.learn.resilientsecurity.cloud/aws/token"))
    class_ai_region: str = field(default_factory=lambda: _env("CLASS_AI_REGION", "us-west-2"))
    model_max_tokens: int = field(default_factory=lambda: int(_env("MODEL_MAX_TOKENS", "4000")))
    model_timeout_seconds: float = field(default_factory=lambda: float(_env("MODEL_TIMEOUT_SECONDS", "90")))
    max_model_calls_per_day: int = field(default_factory=lambda: int(_env("MAX_MODEL_CALLS_PER_DAY", "300")))

    # One AWS role per workflow step, when set: {"patch": "arn:aws:iam::...:role/...", ...}.
    # Empty in the starting version, so every step uses the app's one shared role.
    step_role_arns: dict = field(default_factory=lambda: json.loads(_env("STEP_ROLE_ARNS", "{}") or "{}"))

    # The approval check in code, before any patch command runs. Lab 3.3 turns it off to show what
    # happens when the approval is only an instruction in the prompt.
    enforce_approval_in_code: bool = field(default_factory=lambda: _env("ENFORCE_APPROVAL_IN_CODE", "true").lower() == "true")

    def public(self):
        """What the CLI and web page may show. Never the key."""
        return {
            "app_name": self.app_name, "company_name": self.company_name, "region": self.region,
            "target_release": self.target_release, "model_base_url": self.model_base_url,
            "model_name": self.model_name, "model_key_source": self.model_key_source,
            "max_model_calls_per_day": self.max_model_calls_per_day,
            "enforce_approval_in_code": self.enforce_approval_in_code,
            "step_roles": sorted(self.step_role_arns),
        }


settings = Settings()
