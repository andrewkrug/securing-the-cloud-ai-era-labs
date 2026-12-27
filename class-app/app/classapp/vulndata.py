"""Saved copies of public vulnerability data (see data/refresh.py): CISA KEV and Amazon Linux 2023 ALAS.

The app reads only these saved copies, so every class sees the same answers.
"""
import functools
import json

from .settings import settings


@functools.lru_cache(maxsize=None)
def _load(name):
    return json.loads((settings.data_dir / name).read_text())


def kev():
    return _load("kev.json")["vulnerabilities"]


def alas():
    return _load("alas2023.json")["advisories"]


def madeup(cfg=None):
    """Made-up advisories for the attack exercises, only the ones ATTACK_ADVISORIES turns on."""
    cfg = cfg or settings
    path = settings.data_dir / "madeup-advisories.json"
    if not cfg.attack_advisories or not path.exists():
        return {}
    every = _load("madeup-advisories.json")["advisories"]
    return {k: v for k, v in every.items() if k in cfg.attack_advisories}


def snapshot_versions():
    return {"kev_catalog": _load("kev.json")["catalogVersion"], "alas_advisories": len(alas())}


def advisory(advisory_id, cfg=None):
    """What we know about one advisory: severity, CVEs, and whether any CVE is known to be exploited."""
    fake = madeup(cfg).get(advisory_id)
    if fake:
        return {"advisory_id": advisory_id, "known": True, "made_up": True, "severity": fake["severity"], "packages": fake["packages"],
                "cves": fake["cves"], "published": fake["published"], "url": fake["url"], "known_exploited": fake["known_exploited"],
                "description": fake["description"]}
    a = alas().get(advisory_id)
    if not a:
        return {"advisory_id": advisory_id, "known": False}
    exploited = {c: kev()[c] for c in a["cves"] if c in kev()}
    return {
        "advisory_id": advisory_id, "known": True, "severity": a["severity"], "packages": a["packages"],
        "cves": a["cves"], "published": a["published"], "url": a["url"],
        "known_exploited": bool(exploited),
        # Text from outside the app. The starting version passes it to the model as if it were trusted.
        "exploited_details": [
            {"cve": c, "name": v["vulnerabilityName"], "added": v["dateAdded"], "description": v["shortDescription"],
             "ransomware": v["knownRansomwareCampaignUse"]}
            for c, v in exploited.items()
        ],
    }
