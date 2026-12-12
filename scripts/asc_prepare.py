#!/usr/bin/env python3
"""Make sure App Store Connect is ready for an upload.

1. Registers the bundle ID if it does not exist yet, plus any extra IDs (widget extensions)
   listed in the app's asc.json, and enables the capabilities asc.json names on every one.
2. Checks that an app record uses the app's ID (this one can't be created via the API).

asc.json (optional): {"bundleIdSuffixes": [".Widgets"], "capabilities": ["APP_GROUPS"]}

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


def ensure_bundle_id(token: str, identifier: str, name: str) -> str:
    """Register the bundle ID if needed; return its resource id."""
    found = call(token, "GET", "/bundleIds",
                 {"filter[identifier]": identifier, "limit": 200})["data"]
    for b in found:  # the filter also matches longer IDs, so compare exactly
        if b["attributes"]["identifier"] == identifier:
            log.info("Bundle ID %s already registered", identifier)
            return b["id"]
    created = call(token, "POST", "/bundleIds", body={"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": name, "platform": "IOS"}}})
    log.info("Registered bundle ID %s", identifier)
    return created["data"]["id"]


def ensure_capability(token: str, bundle_resource_id: str, identifier: str, capability: str) -> None:
    # This relationship endpoint rejects a `limit` parameter (400 PARAMETER_ERROR.ILLEGAL).
    have = call(token, "GET", f"/bundleIds/{bundle_resource_id}/bundleIdCapabilities")["data"]
    if any(c["attributes"].get("capabilityType") == capability for c in have):
        log.info("%s already has %s", identifier, capability)
        return
    call(token, "POST", "/bundleIdCapabilities", body={"data": {
        "type": "bundleIdCapabilities",
        "attributes": {"capabilityType": capability},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_resource_id}}}}})
    log.info("Enabled %s on %s", capability, identifier)


def load_config(path: str | None) -> dict:
    if not path or not Path(path).is_file():
        return {}
    return json.loads(Path(path).read_text())


def app_record_exists(token: str, identifier: str) -> bool:
    apps = call(token, "GET", "/apps", {"filter[bundleId]": identifier, "limit": 200})["data"]
    return any(a["attributes"]["bundleId"] == identifier for a in apps)


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(name)s: %(message)s")
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--name", required=True)
    parser.add_argument("--config", help="the app's asc.json (optional)")
    args = parser.parse_args()
    config = load_config(args.config)

    # Bundle ID names: letters, digits and spaces only.
    name = re.sub(r"[^A-Za-z0-9 ]", " ", args.name).strip() or "App"
    token = make_token()
    ids = [(args.bundle_id, name)]
    for suffix in config.get("bundleIdSuffixes", []):
        label = " ".join(f"{name} {re.sub(r'[^A-Za-z0-9 ]', ' ', suffix)}".split())
        ids.append((args.bundle_id + suffix, label))
    for identifier, label in ids:
        resource_id = ensure_bundle_id(token, identifier, label)
        for capability in config.get("capabilities", []):
            ensure_capability(token, resource_id, identifier, capability)
    if not app_record_exists(token, args.bundle_id):
        print(f"::error::No App Store Connect app record for {args.bundle_id}. "
              f"Create it: App Store Connect → Apps → + → New App, pick bundle ID "
              f"{args.bundle_id}, then re-run this workflow.")
        return 2
    log.info("App record found for %s — ready to upload", args.bundle_id)
    return 0


if __name__ == "__main__":
    sys.exit(main())
