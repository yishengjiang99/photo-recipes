#!/usr/bin/env python3
"""Delete ONE App Store version of ProTune AI Camera via the ASC API.

Purpose: remove the DEVELOPER_REJECTED "2.0" version, which occupies the single
editable version slot and blocks creating the next version (2.0.2).

Hard safety rails (this script refuses to do anything else):
- VERSION_STRING must be exactly "2.0" (baked in; any other value aborts).
- The target version must currently read appStoreState == DEVELOPER_REJECTED;
  any other state (or the version being absent) aborts BEFORE any mutating call.
- The only mutating call is DELETE /v1/appStoreVersions/{that one id}.
- After the DELETE, the version list is read back and verified: "2.0" gone,
  every other version present with an unchanged state, count down by exactly 1.

NEVER submits, never creates a version, never touches review submissions.

Env: APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID, APP_STORE_CONNECT_API_KEY_P8,
     BUNDLE_ID (com.ragnus.mvp), VERSION_STRING (must be "2.0")
"""
from __future__ import annotations
import json, os, time
import jwt, requests

BASE = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = os.environ.get("BUNDLE_ID", "com.ragnus.mvp").strip()
VERSION = os.environ.get("VERSION_STRING", "").strip()
EXPECTED_VERSION = "2.0"
EXPECTED_STATE = "DEVELOPER_REJECTED"


def token() -> str:
    now = int(time.time())
    p8 = os.environ["APP_STORE_CONNECT_API_KEY_P8"].replace("\\n", "\n").strip()
    return jwt.encode({"iss": os.environ["APP_STORE_CONNECT_ISSUER_ID"].strip(), "iat": now,
                       "exp": now + 1100, "aud": "appstoreconnect-v1"}, p8, algorithm="ES256",
                      headers={"kid": os.environ["APP_STORE_CONNECT_KEY_ID"].strip()})


def api(method, path, allow=()):
    if method != "GET":
        assert method == "DELETE" and path.startswith("/v1/appStoreVersions/"), \
            f"refusing unexpected mutating call: {method} {path}"
        assert "reviewSubmission" not in path and "Submission" not in path, "never touches submissions"
    r = requests.request(method, BASE + path, timeout=120,
                         headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    if r.status_code >= 300 and r.status_code not in allow:
        raise SystemExit(f"{method} {path} -> {r.status_code}: {r.text[:1500]}")
    try:
        data = r.json() if r.text else {}
    except ValueError:
        data = {"raw": r.text[:500]}
    return r.status_code, data


def version_list(app_id):
    _, vers = api("GET", f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=200")
    out = []
    for v in vers.get("data", []):
        a = v["attributes"]
        out.append((v["id"], a.get("versionString"), a.get("appStoreState")))
    return out


def main():
    if VERSION != EXPECTED_VERSION:
        raise SystemExit(f"ABORT: VERSION_STRING must be exactly {EXPECTED_VERSION!r}, got {VERSION!r}")

    _, apps = api("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")
    if not apps.get("data"):
        raise SystemExit(f"ABORT: app not found for bundleId {BUNDLE_ID}")
    app_id = apps["data"][0]["id"]
    print("APP", app_id, apps["data"][0]["attributes"].get("name"), BUNDLE_ID)

    before = version_list(app_id)
    print("VERSIONS BEFORE:")
    for vid, vs, state in before:
        print(f"  {vs} {state} {vid}")

    targets = [t for t in before if t[1] == EXPECTED_VERSION]
    if len(targets) != 1:
        raise SystemExit(f"ABORT: expected exactly one version {EXPECTED_VERSION!r}, found {len(targets)}")
    target_id, _, target_state = targets[0]
    if target_state != EXPECTED_STATE:
        raise SystemExit(f"ABORT: version {EXPECTED_VERSION} state is {target_state!r}, "
                         f"expected {EXPECTED_STATE!r} — deleting nothing")
    print(f"TARGET VERIFIED: version {EXPECTED_VERSION} id={target_id} state={target_state}")

    status, _ = api("DELETE", f"/v1/appStoreVersions/{target_id}")
    print(f"DELETE /v1/appStoreVersions/{target_id} -> {status}")
    if status != 204:
        raise SystemExit(f"ABORT: unexpected DELETE status {status}")

    after = version_list(app_id)
    print("VERSIONS AFTER:")
    for vid, vs, state in after:
        print(f"  {vs} {state} {vid}")

    if any(vs == EXPECTED_VERSION for _, vs, _ in after):
        raise SystemExit("VERIFY FAILED: version 2.0 still present after DELETE")
    before_others = sorted((vs, st) for vid, vs, st in before if vid != target_id)
    after_others = sorted((vs, st) for _, vs, st in after)
    if before_others != after_others:
        raise SystemExit(f"VERIFY FAILED: other versions changed.\nbefore={before_others}\nafter={after_others}")
    if len(after) != len(before) - 1:
        raise SystemExit("VERIFY FAILED: version count did not drop by exactly 1")
    print("DELETE_VERSION_DONE", EXPECTED_VERSION, target_id, "removed; all other versions unchanged")


if __name__ == "__main__":
    main()
