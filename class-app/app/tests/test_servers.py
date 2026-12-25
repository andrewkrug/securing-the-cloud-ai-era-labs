import pytest

from classapp import servers

DNF = """\
ALAS2023-2026-3110 Important/Sec. amazon-ssm-agent-3.3.5226.0-1.amzn2023.aarch64
ALAS2023-2026-2040 Important/Sec. bind-libs-32:9.18.50-1.amzn2023.0.2.aarch64
ALAS2023-2026-2040 Important/Sec. bind-utils-32:9.18.50-1.amzn2023.0.2.aarch64
ALAS2023-2026-3306 Medium/Sec.    ca-certificates-2025.2.76-1.0.amzn2023.0.4.noarch
not an update line
"""


def test_parse_updates_groups_by_advisory():
    got = {a["advisory_id"]: a for a in servers.parse_updates(DNF)}
    assert set(got) == {"ALAS2023-2026-3110", "ALAS2023-2026-2040", "ALAS2023-2026-3306"}
    assert got["ALAS2023-2026-2040"]["packages"] == ["bind-libs", "bind-utils"]
    assert got["ALAS2023-2026-3306"]["severity"] == "medium"


def test_ids_are_checked_before_they_reach_a_shell():
    with pytest.raises(servers.ServerError):
        servers.patch_script(["ALAS2023-2026-1; rm -rf /"])
    with pytest.raises(servers.ServerError):
        servers.check_ids(["i-123; reboot"])
    with pytest.raises(servers.ServerError):
        servers.undo_script("1 && reboot")


def test_patch_script_leaves_the_ssm_agent_alone():
    s = servers.patch_script(["ALAS2023-2026-3306"])
    assert "--exclude=amazon-ssm-agent" in s and "--advisory=ALAS2023-2026-3306" in s and "--releasever=2023.12.20261211" in s


def test_judge_health():
    ok = servers.judge_health({"still_missing": "", "failed_units": "", "nginx": "active", "http": "200", "reboot_needed": "no"}, "web")
    assert ok == {"healthy": True, "problems": [], "reboot_needed": False}
    bad = servers.judge_health({"still_missing": "ALAS2023-2026-1", "nginx": "failed", "http": "000"}, "web")
    assert not bad["healthy"] and len(bad["problems"]) == 3
