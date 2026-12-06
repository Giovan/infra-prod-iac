#!/usr/bin/env python3
"""Refuse to start Terraform when the credentials it will use are not usable.

Two checks, because one is not enough.

The obvious one is `aws sts get-caller-identity`. It catches the common case —
no AWS_PROFILE, a profile that does not exist, a session nobody logged into.

The second one exists because the first can pass while Terraform still fails.
The AWS CLI keeps assumed-role credentials in ~/.aws/cli/cache and will serve
them for the whole permission-set session, hours after the underlying Identity
Center token has expired. Terraform does not read that cache: it reads the SSO
token in ~/.aws/sso/cache, finds it expired, tries the refresh grant and gets

    SSO OIDC: CreateToken ... InvalidGrantException

which says nothing about which profile, which session, or what to do. So this
looks at the token directly and names the one command that fixes it.

Exit 0 when Terraform will be able to authenticate, 1 otherwise.
"""

from __future__ import annotations

import configparser
import datetime as dt
import hashlib
import json
import os
import pathlib
import subprocess
import sys


def sh(*args: str) -> tuple[int, str]:
    p = subprocess.run(args, capture_output=True, text=True)
    return p.returncode, (p.stdout + p.stderr).strip()


def fail(*lines: str) -> None:
    print()
    for line in lines:
        print(f"  {line}" if line else "")
    print()
    sys.exit(1)


def aws_config() -> configparser.ConfigParser:
    parser = configparser.ConfigParser()
    path = pathlib.Path(os.environ.get("AWS_CONFIG_FILE", "~/.aws/config")).expanduser()
    if path.is_file():
        parser.read(path)
    return parser


def sso_session_for(profile: str) -> str | None:
    """The [sso-session] name a profile points at, or None.

    A profile using the older inline sso_start_url form has no session name;
    its token is cached under a hash of the start URL instead, and this check
    simply does not apply to it.
    """
    cfg = aws_config()
    section = "default" if profile == "default" else f"profile {profile}"
    if not cfg.has_section(section):
        return None
    return cfg.get(section, "sso_session", fallback=None)


def token_expiry(session_name: str) -> dt.datetime | None:
    """When the cached Identity Center token for this session runs out.

    The cache file is named for the sha1 of the session name — the same
    derivation the CLI and the Go SDK both use, which is what makes it safe to
    read from here.
    """
    digest = hashlib.sha1(session_name.encode()).hexdigest()
    path = pathlib.Path("~/.aws/sso/cache").expanduser() / f"{digest}.json"
    if not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text()).get("expiresAt")
    except (json.JSONDecodeError, OSError):
        return None
    if not raw:
        return None
    try:
        return dt.datetime.fromisoformat(raw.replace("Z", "+00:00"))
    except ValueError:
        return None


def main() -> None:
    profile = os.environ.get("AWS_PROFILE", "")
    named = f" for AWS_PROFILE={profile}" if profile else ": AWS_PROFILE is not set"

    code, _ = sh("aws", "sts", "get-caller-identity")
    if code != 0:
        fail(
            f"AWS credentials do not resolve{named}.",
            "",
            "  export AWS_PROFILE=urbani-qa",
            "  aws sso login --profile urbani-qa",
            "  make whoami                      # expect 701179923456",
            "",
            "With no AWS_PROFILE the SDK falls back to [default] in",
            "~/.aws/credentials. If that holds an expired session, both the CLI",
            "and Terraform fail with InvalidClientTokenId during backend init.",
        )

    session = sso_session_for(profile or "default")
    if not session:
        return

    expires = token_expiry(session)
    if expires is None:
        return

    now = dt.datetime.now(dt.timezone.utc)
    if expires > now:
        return

    ago = now - expires
    hours = int(ago.total_seconds() // 3600)
    minutes = int(ago.total_seconds() % 3600 // 60)
    since = f"{hours}h{minutes:02d}m ago" if hours else f"{minutes}m ago"

    fail(
        f"The Identity Center token for [sso-session {session}] expired {since}.",
        "",
        f"  aws sso login --profile {profile or 'default'}",
        "",
        "The AWS CLI still works right now, which is why this is worth stopping",
        "for: it is serving role credentials cached in ~/.aws/cli/cache. Terraform",
        "does not share that cache — it reads the expired token, tries to refresh",
        "it, and fails during backend init with",
        "",
        "  SSO OIDC: CreateToken ... InvalidGrantException",
    )


if __name__ == "__main__":
    main()
