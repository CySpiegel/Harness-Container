#!/usr/bin/env python3
"""Converts .trivyignore.yaml (written as JSON) into a Grype config with ignore rules.

Entries past their expired_at date are left out, so they fail the build again,
matching Trivy's behaviour. Output is JSON, which Grype reads as YAML.

Usage: grype-ignore.py [path/to/.trivyignore.yaml] > grype.yaml
"""
import datetime
import json
import sys

src = sys.argv[1] if len(sys.argv) > 1 else ".trivyignore.yaml"
with open(src) as f:
    doc = json.load(f)

now = datetime.datetime.now(datetime.timezone.utc)
rules = []
for entry in doc.get("vulnerabilities", []):
    expires = entry.get("expired_at")
    if expires and datetime.datetime.fromisoformat(expires.replace("Z", "+00:00")) <= now:
        print(f"expired, not ignored: {entry['id']}", file=sys.stderr)
        continue
    for path in entry.get("paths") or [None]:
        rule = {
            "vulnerability": entry["id"],
            # Grype often reports GHSA IDs; this also matches their CVE aliases
            "include-aliases": True,
            "reason": entry.get("statement", ""),
        }
        if path:
            rule["package"] = {"location": "/" + path.lstrip("/")}
        rules.append(rule)

json.dump({"ignore": rules}, sys.stdout, indent=2)
print()
