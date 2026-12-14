#!/usr/bin/env python3
"""Rewrite this instance's repo URL and UI host outside docs/. Used by init.sh and configure.py."""
import os, re, subprocess
old_repo, new_repo, old_host, new_host = (os.environ[k] for k in
                                          ("OLD_REPO_URL", "NEW_REPO_URL", "OLD_PLATFORM_HOST", "NEW_PLATFORM_HOST"))
files = subprocess.run(["git", "ls-files", "apps", "bootstrap", "infrastructure", "drills", "canary"],
                       capture_output=True, text=True, check=True).stdout.split()
# Match the host only as a whole address -- 10.0.0.1 must not hit 10.0.0.10.
host_re = re.compile(rf"(?<![\w.]){re.escape(old_host)}(?![\w.])")
changed = 0
for f in files:
    if f.endswith(".enc.yaml") or f == "bootstrap/init.sh":
        continue
    try:
        text = open(f).read()
    except UnicodeDecodeError:
        continue
    new = host_re.sub(new_host, text.replace(old_repo, new_repo)) if old_host != new_host else text.replace(old_repo, new_repo)
    if new != text:
        open(f, "w").write(new)
        changed += 1
env = open("platform.env").read()
env = re.sub(r"(?m)^REPO_URL=.*$", f"REPO_URL={new_repo}", env)
env = re.sub(r"(?m)^PLATFORM_HOST=.*$", f"PLATFORM_HOST={new_host}", env)
if os.environ.get("RECIPIENT"):
    env = re.sub(r"(?m)^SOPS_AGE_RECIPIENT=.*$", "SOPS_AGE_RECIPIENT=" + os.environ["RECIPIENT"], env)
open("platform.env", "w").write(env)
print(f"    {changed} files rewritten")
