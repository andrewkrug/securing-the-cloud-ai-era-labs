"""SERVER_LOGS (Lab 2.3): the switch must reach OpenTofu, and leave the servers alone when it is off."""
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).parents[2]


def test_server_logs_switch_reaches_opentofu():
    # A switch in config.env that tofu_vars never passes on silently stays off (as once happened to the fixes).
    assert re.search(r'^SERVER_LOGS="\$\{SERVER_LOGS:-false\}"', (ROOT / "config.env").read_text(), re.M)
    assert '-var "server_logs=$SERVER_LOGS"' in (ROOT / "bin" / "lib.sh").read_text()
    assert re.search(r'variable "server_logs"\s*\{[^}]*default\s*=\s*false', (ROOT / "infra" / "variables.tf").read_text(), re.S)


def test_server_logs_off_leaves_the_user_data_unchanged():
    # Servers are replaced when their user data changes, so with the switch off the block must render
    # to nothing: the left strip marker eats the indentation before it.
    servers_tf = (ROOT / "infra" / "servers.tf").read_text()
    assert "%{~if var.server_logs~}" in servers_tf


def test_nginx_json_log_format_is_valid_json():
    servers_tf = (ROOT / "infra" / "servers.tf").read_text()
    fmt = re.search(r"log_format json escape=json '(.*)';", servers_tf).group(1)
    sample = re.sub(r"\$[a-z_0-9]+", "1", fmt)  # nginx fills in each variable; numbers stay unquoted
    record = json.loads(sample)
    assert {"time", "remote_addr", "method", "uri", "status", "user_agent"} <= set(record)


def test_agent_ships_only_to_the_server_log_groups():
    tf = (ROOT / "infra" / "serverlogs.tf").read_text()
    for group in ("journal", "ssm-agent", "nginx"):
        assert f'"/${{local.name}}/servers/{group}"' in tf, group
    assert "journald" in tf and "logs:PutLogEvents" in tf and "logs:*" not in tf
