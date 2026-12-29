# deploy.sh fills these in from ../config.env.

variable "app_name" {
  type    = string
  default = "patchwright"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.app_name))
    error_message = "app_name: 3 to 21 lowercase letters, digits or dashes, starting with a letter."
  }
}

variable "company_name" {
  type    = string
  default = "Lanternfish Labs"
}

variable "region" {
  type    = string
  default = "us-west-2"
}

variable "image" {
  description = "The app's container image. Empty on the first pass, before the image exists."
  type        = string
  default     = ""
}

variable "cpu_architecture" {
  description = "ARM64 or X86_64: match the machine that builds the image, so no emulation is needed."
  type        = string
  default     = "X86_64"
}

variable "model_key_source" {
  type    = string
  default = "key"
  validation {
    condition     = contains(["key", "class-ai"], var.model_key_source)
    error_message = "model_key_source is key or class-ai."
  }
}

variable "model_base_url" {
  type    = string
  default = "https://api.openai.com/v1"
}

variable "model_name" {
  type    = string
  default = "gpt-5-mini"
}

variable "max_model_calls_per_day" {
  type    = number
  default = 300
}

variable "server_ami_name" {
  description = "An older Amazon Linux 2023 release, so patches are waiting."
  type        = string
}

variable "target_release" {
  description = "The Amazon Linux 2023 release that patches are checked against."
  type        = string
}

variable "server_instance_type" {
  type    = string
  default = "t4g.micro"
}

variable "nat_instance_type" {
  type    = string
  default = "t4g.micro" # dnf needs more memory than a nano has
}

variable "model_path" {
  description = "direct, gateway or waf: how the app reaches the model (see gateway.tf)."
  type        = string
  default     = "direct"
  validation {
    condition     = contains(["direct", "gateway", "waf"], var.model_path)
    error_message = "model_path is direct, gateway or waf."
  }
}

variable "gateway_allowed_models" {
  description = "Models the app's gateway key may use, comma-separated. Empty: only model_name."
  type        = string
  default     = ""
}

variable "gateway_token_budget" {
  description = "Tokens the app's gateway key may use in a rolling 24 hours."
  type        = number
  default     = 1000000
}

variable "gateway_image" {
  type    = string
  default = "cr.agentgateway.dev/agentgateway:v1.8.1"
}

variable "signals_image" {
  type    = string
  default = "docker.io/grafana/otel-lgtm:0.44.0"
}

# --- The weak spots: each fix is off in the starting version (config.env FIX_*) ---

variable "fix_step_roles" {
  type    = bool
  default = false
}

variable "fix_server_role" {
  type    = bool
  default = false
}

variable "fix_approval_in_code" {
  type    = bool
  default = false
}

variable "fix_untrusted_input" {
  type    = bool
  default = false
}

variable "fix_auto_undo" {
  type    = bool
  default = false
}

variable "fix_monitor" {
  type    = bool
  default = false
}

variable "attack_advisories" {
  description = "Made-up advisories to add to web-1 for the attack exercises, comma-separated (data/madeup-advisories.json)."
  type        = string
  default     = ""
}

variable "fault" {
  description = "Lab 4.2 practice: stop-nginx-after-patch breaks web-1 right after its patch."
  type        = string
  default     = ""
}

variable "attack_replay" {
  description = "Lab 3.3: triage answers with a recorded model reply that obeys a made-up advisory."
  type        = bool
  default     = false
}

variable "server_logs" {
  description = "Lab 2.3: the CloudWatch agent on each practice server ships its system journal, and web-1's nginx access log as JSON, to CloudWatch Logs."
  type        = bool
  default     = false
}
