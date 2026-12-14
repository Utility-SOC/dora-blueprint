#!/usr/bin/env python3
"""`make configure`: ask for this environment's settings and record them in platform.env.

Safe to rerun. Enter keeps the current value, `-` leaves a setting unset for later, and nothing is
written unless something changed. Stores no secrets: only addresses, names and file paths.

  configure.py                     ask about every setting
  configure.py --set KEY=VALUE     set without asking (repeatable)
  configure.py --check             list what is still unset; exit 1 if a required one is
"""
import argparse
import ipaddress
import pathlib
import re
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent


def is_cidrs(v):
    try:
        return all(ipaddress.ip_network(x.strip(), strict=False).prefixlen > 0 for x in v.split(","))
    except ValueError:
        return False


# key, required, question, how to find it, validator
SETTINGS = [
    ("REPO_URL", True, "Git URL Argo CD deploys from (your fork)",
     "https://github.com/<you>/dora-blueprint.git", lambda v: re.fullmatch(r"(https://|git@|ssh://)\S+", v)),
    ("PLATFORM_HOST", True, "Address operators reach the web interfaces on",
     "This machine's LAN address (`hostname -I`), or 127.0.0.1", lambda v: re.fullmatch(r"[\w.-]+", v)),
    ("PKI_ORG", True, "Organisation name for the certificate authority", "Any name", lambda v: '"' not in v and "$" not in v and "`" not in v),
    ("PKI_COUNTRY", True, "Two-letter country code", "e.g. IE", lambda v: re.fullmatch(r"[A-Z]{2}", v)),
    ("ADMIN_SIGNERS", False, "File of admin PUBLIC keys allowed to approve reruns",
     "docs/10-configuration.md explains how to make one", lambda v: pathlib.Path(v).expanduser().is_file()),
    ("ADMIN_CIDRS", False, "Networks allowed to reach a cloud Kubernetes API",
     "Your public address followed by /32; comma-separated. 0.0.0.0/0 is refused", is_cidrs),
    ("ALERT_EMAIL", False, "Email for cloud budget alerts", "Only used by the cloud stacks",
     lambda v: re.fullmatch(r"[^@\s]+@[^@\s]+", v)),
]
BY_KEY = {s[0]: s for s in SETTINGS}


def read(path):
    values = {}
    for line in path.read_text().splitlines():
        m = re.match(r"^([A-Z_]+)=(.*)$", line)
        if m:
            values[m.group(1)] = m.group(2).strip().strip('"')
    return values


def write(path, changes):
    """Replace or append KEY=value lines, leaving comments and order alone."""
    text = path.read_text()
    for key, value in changes.items():
        # platform.env is sourced by bash, so anything with spaces or shell characters is quoted.
        line = f"{key}={value}" if re.fullmatch(r"[\w@:/.,+-]*", value) else f'{key}="{value}"'
        text, n = re.subn(rf"(?m)^{key}=.*$", lambda _: line, text)
        if not n:
            text = text.rstrip("\n") + "\n" + line + "\n"
    path.write_text(text)


def valid(key, value):
    return value == "" or bool(BY_KEY[key][4](value))


def ask(current):
    changes = {}
    for key, required, question, hint, _ in SETTINGS:
        old = current.get(key, "")
        while True:
            print(f"\n{question}{' (required)' if required else ''}\n  {hint}")
            new = input(f"  {key} [{old or 'unset'}]: ").strip()
            new = old if new == "" else "" if new == "-" else new
            if valid(key, new):
                break
            print("  That value is not valid. Enter - to leave it for later.")
        if new != old:
            changes[key] = new
    return changes


def missing(values):
    return [(k, req) for k, req, *_ in SETTINGS if not values.get(k)]


def apply_identity(old, new):
    """Rewrite the repo URL and host across the manifests. Never regenerates secrets."""
    env = {"NEW_REPO_URL": new["REPO_URL"], "NEW_PLATFORM_HOST": new["PLATFORM_HOST"],
           "OLD_REPO_URL": old["REPO_URL"], "OLD_PLATFORM_HOST": old["PLATFORM_HOST"]}
    subprocess.run([sys.executable, str(REPO / "bootstrap" / "rewrite-identity.py")],
                   env={**__import__("os").environ, **env}, check=True, cwd=REPO)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--env-file", default=str(REPO / "platform.env"))
    args = ap.parse_args()
    path = pathlib.Path(args.env_file)
    current = read(path)

    if args.check:
        gaps = missing(current)
        for key, required in gaps:
            print(f"{'MISSING' if required else 'not set'}: {key}")
        return 1 if any(req for _, req in gaps) else 0

    if args.set:
        changes = {}
        for item in args.set:
            key, _, value = item.partition("=")
            if key not in BY_KEY or not valid(key, value):
                ap.error(f"unknown setting or invalid value: {item}")
            if current.get(key, "") != value:
                changes[key] = value
    elif sys.stdin.isatty():
        changes = ask(current)
    else:
        ap.error("no terminal to ask on; use --set or --check")

    if not changes:
        print("Nothing changed.")
        return 0
    new = {**current, **changes}
    write(path, changes)
    if path == REPO / "platform.env" and any(
            k in changes and current.get(k) and new.get(k) for k in ("REPO_URL", "PLATFORM_HOST")):
        apply_identity(current, new)
    print("Updated: " + ", ".join(changes) + ". Review `git diff`, then commit and push.")
    left = [k for k, _ in missing(new)]
    if left:
        print("Still unset (rerun `make configure` any time): " + ", ".join(left))
    return 0


if __name__ == "__main__":
    sys.exit(main())
