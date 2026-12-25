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
