#!/usr/bin/env python3
"""Make sure App Store Connect is ready for an upload.

1. Registers the bundle ID if it does not exist yet.
2. Checks that an app record uses it (this one can't be created via the API).

Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (path to the .p8 file).
Exit 0 = ready to upload, 2 = app record missing (bundle ID now registered), 1 = error.
"""
import argparse
import json
import logging
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import jwt

API = "https://api.appstoreconnect.apple.com/v1"
log = logging.getLogger("asc")


def make_token() -> str:
    key = Path(os.environ["ASC_KEY_PATH"]).read_text()
    now = int(time.time())
    payload = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900,
               "aud": "appstoreconnect-v1"}
    return jwt.encode(payload, key, algorithm="ES256",
                      headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(token: str, method: str, path: str, params: dict | None = None,
         body: dict | None = None) -> dict:
    url = f"{API}{path}"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        detail = err.read().decode(errors="replace")
        raise SystemExit(f"::error::App Store Connect {method} {path} -> {err.code}: {detail}")


def ensure_bundle_id(token: str, identifier: str, name: str) -> None:
    found = call(token, "GET", "/bundleIds",
                 {"filter[identifier]": identifier, "limit": 200})["data"]
    if any(b["attributes"]["identifier"] == identifier for b in found):
        log.info("Bundle ID %s already registered", identifier)
        return
    call(token, "POST", "/bundleIds", body={"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": name, "platform": "IOS"}}})
    log.info("Registered bundle ID %s", identifier)


def app_record_exists(token: str, identifier: str) -> bool:
    apps = call(token, "GET", "/apps", {"filter[bundleId]": identifier, "limit": 200})["data"]
    return any(a["attributes"]["bundleId"] == identifier for a in apps)


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(name)s: %(message)s")
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--name", required=True)
    args = parser.parse_args()

    # Bundle ID names: letters, digits and spaces only.
    name = re.sub(r"[^A-Za-z0-9 ]", " ", args.name).strip() or "App"
    token = make_token()
    ensure_bundle_id(token, args.bundle_id, name)
    if not app_record_exists(token, args.bundle_id):
        print(f"::error::No App Store Connect app record for {args.bundle_id}. "
              f"Create it: App Store Connect → Apps → + → New App, pick bundle ID "
              f"{args.bundle_id}, then re-run this workflow.")
        return 2
    log.info("App record found for %s — ready to upload", args.bundle_id)
    return 0


if __name__ == "__main__":
    sys.exit(main())
