#!/usr/bin/env python3
"""Refresh the saved vulnerability data. Run this only when you mean to change what every class sees.

    python3 data/refresh.py

Writes two files next to this script:
  kev.json       CISA Known Exploited Vulnerabilities, trimmed to the fields the app uses
  alas2023.json  Amazon Linux 2023 security advisories (ALAS), from the public RSS feed

The app reads these saved copies, never the live feeds, so a lab gives the same answer every time.
Standard library only.
"""
import json
import re
import sys
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

KEV_URL = "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json"
ALAS_URL = "https://alas.aws.amazon.com/AL2023/alas.rss"
HERE = Path(__file__).resolve().parent


def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "class-app-data-refresh"}), timeout=60) as r:
        return r.read()


def kev(raw):
    data = json.loads(raw)
    keep = ("vendorProject", "product", "vulnerabilityName", "dateAdded", "shortDescription", "knownRansomwareCampaignUse")
    return {
        "source": KEV_URL,
        "catalogVersion": data["catalogVersion"],
        "dateReleased": data["dateReleased"],
        "vulnerabilities": {v["cveID"]: {k: v.get(k) for k in keep} for v in data["vulnerabilities"]},
    }


def alas(raw):
    title = re.compile(r"^(ALAS2023-\d{4}-\d+) \((\w+)\): (.+)$")
    advisories = {}
    for item in ET.fromstring(raw).iter("item"):
        m = title.match((item.findtext("title") or "").strip())
        if not m:
            continue
        advisory_id, severity, packages = m.groups()
        advisories[advisory_id] = {
            "severity": severity,
            "packages": [p.strip() for p in packages.split(",")],
            "cves": sorted(set(re.findall(r"CVE-\d{4}-\d+", item.findtext("description") or ""))),
            "published": (item.findtext("pubDate") or "").strip(),
            "url": (item.findtext("link") or "").strip(),
        }
    return {"source": ALAS_URL, "advisories": dict(sorted(advisories.items()))}


def main():
    out = {"kev.json": kev(fetch(KEV_URL)), "alas2023.json": alas(fetch(ALAS_URL))}
    for name, data in out.items():
        (HERE / name).write_text(json.dumps(data, indent=0, sort_keys=False) + "\n")
    print(f"KEV {out['kev.json']['catalogVersion']}: {len(out['kev.json']['vulnerabilities'])} CVEs")
    print(f"ALAS2023: {len(out['alas2023.json']['advisories'])} advisories")


if __name__ == "__main__":
    sys.exit(main())
