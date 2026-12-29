#!/usr/bin/env python3
"""Rename ONE App Store version of ProTune AI Camera via the ASC API: "2.0" -> "2.0.2".

Purpose: ASC refuses to delete a version that has an uploaded build (proven
2026-12-28, run 52432869291: DELETE -> 409 STATE_ERROR), so the DEVELOPER_REJECTED
"2.0" record (build 102 attached) is REUSED for the 2.0.2 submission: rename its
versionString to "2.0.2", after which asc-submit-app-store.yml syncs the listing,
swaps the build to 107, and submits.

Hard safety rails (this script refuses to do anything else):
- VERSION_ID, FROM_VERSION ("2.0") and TO_VERSION ("2.0.2") are baked in; there
  are no inputs to get wrong.
- Pre-read: the version with that id must currently read versionString == "2.0"
  AND appStoreState == DEVELOPER_REJECTED; anything else aborts BEFORE any
  mutating call. No other version may already carry versionString "2.0.2".
- The only mutating call is PATCH /v1/appStoreVersions/{that one id} setting
  attributes.versionString = "2.0.2".
- Read-back: the same id must then read versionString == "2.0.2"; the state is
  printed verbatim (expected to remain DEVELOPER_REJECTED / editable).

NEVER submits, never creates or deletes a version, never touches builds,
listings, or review submissions.

Env: APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID, APP_STORE_CONNECT_API_KEY_P8,
     BUNDLE_ID (com.ragnus.mvp)
"""
from __future__ import annotations
import json, os, time
import jwt, requests

BASE = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = os.environ.get("BUNDLE_ID", "com.ragnus.mvp").strip()
VERSION_ID = "432ee63c-8b2a-4098-86e6-98b6da0896a2"
FROM_VERSION = "2.0"
TO_VERSION = "2.0.2"
EXPECTED_STATE = "DEVELOPER_REJECTED"


def token() -> str:
    now = int(time.time())
    p8 = os.environ["APP_STORE_CONNECT_API_KEY_P8"].replace("\\n", "\n").strip()
    return jwt.encode({"iss": os.environ["APP_STORE_CONNECT_ISSUER_ID"].strip(), "iat": now,
                       "exp": now + 1100, "aud": "appstoreconnect-v1"}, p8, algorithm="ES256",
                      headers={"kid": os.environ["APP_STORE_CONNECT_KEY_ID"].strip()})


def api(method, path, payload=None, allow=()):
    if method != "GET":
        assert method == "PATCH" and path == f"/v1/appStoreVersions/{VERSION_ID}", \
            f"refusing unexpected mutating call: {method} {path}"
        assert payload is not None and \
            payload["data"]["attributes"] == {"versionString": TO_VERSION} and \
            payload["data"]["id"] == VERSION_ID, "refusing unexpected PATCH payload"
    r = requests.request(method, BASE + path, timeout=120,
                         data=json.dumps(payload) if payload is not None else None,
                         headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    if r.status_code >= 300 and r.status_code not in allow:
        raise SystemExit(f"{method} {path} -> {r.status_code}: {r.text[:1500]}")
    try:
        data = r.json() if r.text else {}
    except ValueError:
        data = {"raw": r.text[:500]}
    return r.status_code, data


def get_version():
    _, v = api("GET", f"/v1/appStoreVersions/{VERSION_ID}")
    d = v.get("data") or {}
    a = d.get("attributes") or {}
    return d.get("id"), a.get("versionString"), a.get("appStoreState")


def main():
    _, apps = api("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")
    if not apps.get("data"):
        raise SystemExit(f"ABORT: app not found for bundleId {BUNDLE_ID}")
    app_id = apps["data"][0]["id"]
    print("APP", app_id, apps["data"][0]["attributes"].get("name"), BUNDLE_ID)

    _, vers = api("GET", f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=200")
    print("VERSIONS BEFORE:")
    for v in vers.get("data", []):
        a = v["attributes"]
        print(f"  {a.get('versionString')} {a.get('appStoreState')} {v['id']}")
    if any((v["attributes"].get("versionString") == TO_VERSION) and v["id"] != VERSION_ID
           for v in vers.get("data", [])):
        raise SystemExit(f"ABORT: another version already carries versionString {TO_VERSION!r}")

    vid, vs, state = get_version()
    print(f"TARGET READ: id={vid} versionString={vs} appStoreState={state}")
    if vid != VERSION_ID:
        raise SystemExit(f"ABORT: read-back id {vid!r} != expected {VERSION_ID!r}")
    if vs != FROM_VERSION:
        raise SystemExit(f"ABORT: versionString is {vs!r}, expected {FROM_VERSION!r} — renaming nothing")
    if state != EXPECTED_STATE:
        raise SystemExit(f"ABORT: appStoreState is {state!r}, expected {EXPECTED_STATE!r} — renaming nothing")
    print(f"TARGET VERIFIED: version {FROM_VERSION} id={vid} state={state}")

    payload = {"data": {"type": "appStoreVersions", "id": VERSION_ID,
                        "attributes": {"versionString": TO_VERSION}}}
    status, _ = api("PATCH", f"/v1/appStoreVersions/{VERSION_ID}", payload=payload)
    print(f"PATCH /v1/appStoreVersions/{VERSION_ID} versionString -> {TO_VERSION}: HTTP {status}")

    vid2, vs2, state2 = get_version()
    print(f"READ-BACK: id={vid2} versionString={vs2} appStoreState={state2}")
    if vid2 != VERSION_ID or vs2 != TO_VERSION:
        raise SystemExit(f"VERIFY FAILED: read-back id={vid2} versionString={vs2}, "
                         f"expected id={VERSION_ID} versionString={TO_VERSION}")
    print("RENAME_VERSION_DONE", FROM_VERSION, "->", TO_VERSION, VERSION_ID, "state:", state2)


if __name__ == "__main__":
    main()
