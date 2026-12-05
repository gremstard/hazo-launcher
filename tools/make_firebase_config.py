#!/usr/bin/env python3
"""~/hazo/secrets/firebase.txt (the JS snippet Firebase shows for a Web app)
-> config/firebase.json for the launcher. Only the three fields sign-in needs.
The output is gitignored; tools/release.sh runs this before every export."""
import json, os, re, sys
src = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/hazo/secrets/firebase.txt")
text = open(src, encoding="utf-8").read()
cfg = {}
for key in ("apiKey", "authDomain", "projectId"):
    m = re.search(r'%s\s*:\s*"([^"]+)"' % key, text)
    if not m:
        sys.exit(f"{key} missing in {src}")
    cfg[key] = m.group(1)
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "config", "firebase.json")
json.dump(cfg, open(out, "w"), indent=1)
print("config/firebase.json written (project %s)" % cfg["projectId"][:3] + "...")
