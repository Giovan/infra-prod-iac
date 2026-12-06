#!/usr/bin/env python3
"""Print a short-lived ElastiCache IAM auth token: the Valkey password.

The cache authenticates clients as IAM principals, not with a shared secret, so
there is no password to store or rotate. What a client sends as the password is
a SigV4-presigned URL for the elasticache:Connect action, valid for 15 minutes
and bound to whoever signed it.

AWS ships no CLI equivalent — there is no `aws elasticache generate-auth-token`
the way there is `aws rds generate-db-auth-token` — and the documented recipe
imports botocore, which is not importable from the system python on a machine
whose only AWS install is the v2 CLI (it bundles its own interpreter). So this
signs with the standard library and takes the credentials from
`aws configure export-credentials`, which every v2 CLI has.

    ./tools/valkey-token.py                       # defaults below
    ./tools/valkey-token.py --user other-user --group other-replication-group

Usage, with the tunnel from `make tunnel DB=valkey` running:

    redis-cli -h 127.0.0.1 -p 16379 --tls \\
      --sni master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com \\
      --user urbaniqa-qa-appuser --pass "$(./tools/valkey-token.py)" PING

--sni matters: the tunnel makes the server look like 127.0.0.1, but the
certificate is issued for the cache's real hostname, and without the name to
check against, verification fails. It is the right fix; --insecure is not.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import hmac
import json
import subprocess
import sys
import urllib.parse

SERVICE = "elasticache"
ALGORITHM = "AWS4-HMAC-SHA256"


def credentials(profile: str | None) -> dict:
    cmd = ["aws", "configure", "export-credentials", "--format", "process"]
    if profile:
        cmd += ["--profile", profile]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    except FileNotFoundError:
        sys.exit("aws (v2) is not on PATH")
    except subprocess.CalledProcessError as e:
        sys.exit(f"could not read credentials: {e.stderr.strip() or 'aws sso login first'}")
    return json.loads(out)


def whoami(profile: str | None) -> str:
    """The identity the token will be signed as.

    Printed to stderr, never stdout, because stdout is the token and goes
    straight into --pass. Worth the extra round trip: a token signed by the
    wrong principal is rejected as WRONGPASS, which reads like a bad password
    and is nothing of the sort. The common way to get there is an unset
    AWS_PROFILE falling back to [default].
    """
    cmd = ["aws", "sts", "get-caller-identity", "--query", "Arn", "--output", "text"]
    if profile:
        cmd += ["--profile", profile]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else "(could not resolve)"


def sign(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def token(user: str, group: str, region: str, creds: dict, expires: int) -> str:
    now = dt.datetime.now(dt.timezone.utc)
    stamp = now.strftime("%Y%m%dT%H%M%SZ")
    datestamp = now.strftime("%Y%m%d")
    scope = f"{datestamp}/{region}/{SERVICE}/aws4_request"

    params = {
        "Action": "connect",
        "User": user,
        "X-Amz-Algorithm": ALGORITHM,
        "X-Amz-Credential": f"{creds['AccessKeyId']}/{scope}",
        "X-Amz-Date": stamp,
        "X-Amz-Expires": str(expires),
        "X-Amz-SignedHeaders": "host",
    }
    if creds.get("SessionToken"):
        params["X-Amz-Security-Token"] = creds["SessionToken"]

    # Query parameters are signed in sorted order, each component encoded with
    # nothing left unreserved but the RFC 3986 unreserved set.
    canonical_query = urllib.parse.urlencode(sorted(params.items()), quote_via=urllib.parse.quote, safe="-_.~")
    canonical_request = "\n".join([
        "GET",
        "/",
        canonical_query,
        f"host:{group}\n",
        "host",
        hashlib.sha256(b"").hexdigest(),
    ])
    to_sign = "\n".join([
        ALGORITHM,
        stamp,
        scope,
        hashlib.sha256(canonical_request.encode()).hexdigest(),
    ])

    k = sign(f"AWS4{creds['SecretAccessKey']}".encode(), datestamp)
    k = sign(k, region)
    k = sign(k, SERVICE)
    k = sign(k, "aws4_request")
    signature = hmac.new(k, to_sign.encode(), hashlib.sha256).hexdigest()

    # The password is the presigned URL with the scheme stripped.
    return f"{group}/?{canonical_query}&X-Amz-Signature={signature}"


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--user", default="urbaniqa-qa-appuser", help="ElastiCache user id")
    p.add_argument("--group", default="urbaniqa-qa-valkey", help="replication group id (not the endpoint)")
    p.add_argument("--region", default="us-east-2")
    p.add_argument("--profile", default=None, help="AWS profile; default is the environment's")
    p.add_argument("--expires", type=int, default=900, help="seconds, 900 max")
    p.add_argument("--quiet", action="store_true", help="do not print the signing identity to stderr")
    args = p.parse_args()

    creds = credentials(args.profile)
    if not args.quiet:
        print(f"signing as {whoami(args.profile)}", file=sys.stderr)
    print(token(args.user, args.group, args.region, creds, args.expires))


if __name__ == "__main__":
    main()
