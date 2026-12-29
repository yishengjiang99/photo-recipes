#!/usr/bin/env python3
"""Cancel the DRAFT review submission that is holding ProTune version "2.0".

Purpose: at 18:07 PT on 2026-12-28 the owner accidentally tapped "Add for Review"
on the DEVELOPER_REJECTED 2.0 version page, which created a draft reviewSubmission
containing the 2.0 version and flipped the version's API appStoreState to
READY_FOR_REVIEW. The guarded delete_version.py refuses to delete a version in
that state. Canceling the draft returns the version to DEVELOPER_REJECTED so the
delete can proceed.

How the draft is freed: PATCH /v1/reviewSubmissions/{id} with canceled=true is
only for submissions that were actually submitted — for this never-submitted
draft it returns 409 "Resource is not in cancellable state" (observed in run
52432290649), and DELETE on the submission itself is refused for drafts. The
API operation that releases the version is DELETE
/v1/reviewSubmissionItems/{item_id} (App Store Connect API 1.7+) — the API
equivalent of the minus button in the ASC web UI. Removing the draft's sole
item returns the version to DEVELOPER_REJECTED and leaves an empty draft
shell behind (same as the September shells, which are harmless).

Hard safety rails (this script refuses to do anything else):
- The target is exactly one appStoreVersion id (baked in below); the script first
  verifies that id's versionString is "2.0" and aborts otherwise.
- A submission is canceled ONLY if ALL of these hold:
  * its state is READY_FOR_REVIEW (a draft — never submitted),
  * it has no submittedDate,
  * its item set is EXACTLY ONE item, and that item is the 2.0 appStoreVersion.
- If a submission contains the 2.0 version together with ANY other item -> ABORT.
- If the 2.0 version appears in any submission in a submitted/live state
  (WAITING_FOR_REVIEW, IN_REVIEW, UNRESOLVED_ISSUES, CANCELING, ...) -> ABORT.
- Historical submissions (COMPLETE) that mention 2.0 are noted and left alone.
- Submissions that do not contain 2.0 (e.g. the September drafts) are untouched.
- The only mutating call is DELETE /v1/reviewSubmissionItems/{item_id} for the
  single qualifying item, enforced in api().
- After the removal, the submission's item list is re-read (must be empty) and
  the version list is read back and printed (2.0's state is informational
  here; the delete workflow performs its own guarded check).

Env: APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID, APP_STORE_CONNECT_API_KEY_P8,
     BUNDLE_ID (com.ragnus.mvp)
"""
from __future__ import annotations
import json, os, time
import jwt, requests

BASE = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = os.environ.get("BUNDLE_ID", "com.ragnus.mvp").strip()
TARGET_VERSION_ID = "432ee63c-8b2a-4098-86e6-98b6da0896a2"
TARGET_VERSION_STRING = "2.0"
DRAFT_STATE = "READY_FOR_REVIEW"
HISTORICAL_STATES = {"COMPLETE"}
SUBMITTED_STATES = {"WAITING_FOR_REVIEW", "IN_REVIEW", "UNRESOLVED_ISSUES",
                    "CANCELING", "SUBMITTING", "READY_FOR_SALE"}


def token() -> str:
    now = int(time.time())
    p8 = os.environ["APP_STORE_CONNECT_API_KEY_P8"].replace("\\n", "\n").strip()
    return jwt.encode({"iss": os.environ["APP_STORE_CONNECT_ISSUER_ID"].strip(), "iat": now,
                       "exp": now + 1100, "aud": "appstoreconnect-v1"}, p8, algorithm="ES256",
                      headers={"kid": os.environ["APP_STORE_CONNECT_KEY_ID"].strip()})


def api(method, path, body=None, allow=()):
    if method not in ("GET", "DELETE"):
        raise AssertionError(f"refusing unexpected method: {method} {path}")
    if method == "DELETE":
        assert path.startswith("/v1/reviewSubmissionItems/") and path.count("/") == 3, \
            f"refusing unexpected mutating call: {method} {path}"
        assert body is None, "item removal takes no body"
    r = requests.request(method, BASE + path, timeout=120,
                         data=json.dumps(body) if body is not None else None,
                         headers={"Authorization": "Bearer " + token(),
                                  "Content-Type": "application/json"})
    if r.status_code >= 300 and r.status_code not in allow:
        raise SystemExit(f"{method} {path} -> {r.status_code}: {r.text[:1500]}")
    try:
        data = r.json() if r.text else {}
    except ValueError:
        data = {"raw": r.text[:500]}
    return r.status_code, data


def get_all(path):
    """Follow pagination links and return the merged data list."""
    out = []
    url = path
    while url:
        _, page = api("GET", url)
        out.extend(page.get("data", []))
        nxt = (page.get("links") or {}).get("next")
        url = nxt[len(BASE):] if nxt and nxt.startswith(BASE) else None
    return out


def get_all_with_included(path):
    """Follow pagination; return (data list, {(type, id): resource} from `included`)."""
    out, included = [], {}
    url = path
    while url:
        _, page = api("GET", url)
        out.extend(page.get("data", []))
        for res in page.get("included", []) or []:
            included[(res.get("type"), res.get("id"))] = res
        nxt = (page.get("links") or {}).get("next")
        url = nxt[len(BASE):] if nxt and nxt.startswith(BASE) else None
    return out, included


def submission_items(sub_id):
    # The plain items list does NOT populate the appStoreVersion relationship
    # linkage (observed in run 52431707308: version_id=None for every item,
    # a false negative). Request include=appStoreVersion so ASC returns the
    # linkage plus the full version resources under `included`; if linkage is
    # still absent, fall back to the relationship's `related` link, whose URL
    # tail is the version id.
    items, included = get_all_with_included(
        f"/v1/reviewSubmissions/{sub_id}/items?include=appStoreVersion&limit=200")
    out = []
    for it in items:
        rels = it.get("relationships", {}) or {}
        ver_rel = rels.get("appStoreVersion") or {}
        ver = ver_rel.get("data") or {}
        version_id = ver.get("id")
        if not version_id:
            related = ((ver_rel.get("links") or {}).get("related") or "").rstrip("/")
            if related:
                version_id = related.rsplit("/", 1)[-1] or None
        version_string = None
        if version_id:
            res = included.get(("appStoreVersions", version_id)) or {}
            version_string = (res.get("attributes") or {}).get("versionString")
        other = [k for k, v in rels.items()
                 if k != "appStoreVersion" and (v or {}).get("data")]
        out.append({"item_id": it["id"], "state": it.get("attributes", {}).get("state"),
                    "version_id": version_id, "version_string": version_string,
                    "other_relationships": other})
    return out


def main():
    _, apps = api("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")
    if not apps.get("data"):
        raise SystemExit(f"ABORT: app not found for bundleId {BUNDLE_ID}")
    app_id = apps["data"][0]["id"]
    print("APP", app_id, apps["data"][0]["attributes"].get("name"), BUNDLE_ID)

    # Sanity: the baked-in id must really be version "2.0".
    _, v = api("GET", f"/v1/appStoreVersions/{TARGET_VERSION_ID}")
    vattrs = (v.get("data") or {}).get("attributes", {})
    print(f"TARGET VERSION CHECK: id={TARGET_VERSION_ID} versionString={vattrs.get('versionString')} "
          f"state={vattrs.get('appStoreState')}")
    if vattrs.get("versionString") != TARGET_VERSION_STRING:
        raise SystemExit(f"ABORT: target id is version {vattrs.get('versionString')!r}, "
                         f"expected {TARGET_VERSION_STRING!r} — canceling nothing")

    subs = get_all(f"/v1/apps/{app_id}/reviewSubmissions?filter[platform]=IOS&limit=50")
    print(f"REVIEW SUBMISSIONS ({len(subs)}):")
    containing = []
    for s in subs:
        a = s.get("attributes", {})
        items = submission_items(s["id"])
        has_target = any(i["version_id"] == TARGET_VERSION_ID for i in items)
        print(f"  SUB {s['id']} state={a.get('state')} submittedDate={a.get('submittedDate')} "
              f"items={len(items)} contains_2_0={has_target}")
        for i in items:
            print(f"      item {i['item_id']} state={i['state']} version_id={i['version_id']} "
                  f"version_string={i['version_string']} other={i['other_relationships']}")
        if has_target:
            containing.append((s, a, items))

    to_cancel = []
    for s, a, items in containing:
        state = a.get("state")
        if state in HISTORICAL_STATES:
            print(f"  NOTE: {s['id']} is historical ({state}); left alone")
            continue
        if state != DRAFT_STATE or a.get("submittedDate"):
            raise SystemExit(
                f"ABORT: version 2.0 is in submission {s['id']} with state={state!r} "
                f"submittedDate={a.get('submittedDate')!r} — not a cancelable draft; canceling nothing")
        if len(items) != 1 or items[0]["version_id"] != TARGET_VERSION_ID or items[0]["other_relationships"]:
            raise SystemExit(
                f"ABORT: draft {s['id']} contains 2.0 plus other items ({items}) — canceling nothing")
        to_cancel.append((s["id"], items[0]["item_id"]))

    if not to_cancel:
        print("NO_DRAFT_CONTAINS_2_0 — nothing to cancel")
    for sid, item_id in to_cancel:
        status, resp = api("DELETE", f"/v1/reviewSubmissionItems/{item_id}",
                           allow=(404,))
        print(f"REMOVE_ITEM {item_id} from {sid} -> DELETE {status}: "
              f"{json.dumps(resp)[:300]}")
        remaining = submission_items(sid)
        print(f"  items after removal: {len(remaining)} {remaining}")
        if remaining:
            raise SystemExit(
                f"ABORT: submission {sid} still has items after removal: {remaining}")
        print(f"ITEM_REMOVED {item_id} from {sid}; draft is now an empty shell")
        for attempt in range(12):
            _, vref = api("GET", f"/v1/appStoreVersions/{TARGET_VERSION_ID}")
            vst = (vref.get("data") or {}).get("attributes", {}).get("appStoreState")
            print(f"  version poll {attempt + 1}: {vst}")
            if vst == "DEVELOPER_REJECTED":
                break
            time.sleep(10)

    _, vers = api("GET", f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=200")
    print("VERSIONS AFTER:")
    for ver in vers.get("data", []):
        a = ver["attributes"]
        print(f"  {a.get('versionString')} {a.get('appStoreState')} {ver['id']}")
    print("CANCEL_DRAFT_DONE", ",".join(sid for sid, _ in to_cancel)
          if to_cancel else "(none needed)")


if __name__ == "__main__":
    main()
