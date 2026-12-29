# ProTune 2.0.2 submission post-mortem

## Outcome

ProTune **2.0.2 (build 107)** was submitted for App Store review on
2026-12-29T03:49:28Z and reached **WAITING_FOR_REVIEW**.

- Submission: `c95a45d1-30e4-4ec3-a0c3-58b4ea432f65`
- App Store version record: `432ee63c-8b2a-4098-86e6-98b6da0896a2`
- Final verification: `asc-status` read-back, run `52444023130`

The submission itself was routine once the version record was in the right
shape. Most of the work went into discovering why the apparently obvious
routes—create a new 2.0.2 version or delete the pulled 2.0 version—were not
available.

## Why it was complicated

### 1. The verified build and the editable version had different strings

Build 107, the build verified on the phone, carried marketing version
**2.0.2**. App Store Connect's only editable iOS version record was still
**2.0**, in `DEVELOPER_REJECTED` state with build 102 attached. The developer
had pulled that version on Dec 27.

A build can only be attached to an App Store version whose version string
matches the build's marketing version. Build 107 therefore could not simply be
swapped onto the existing 2.0 record while that record remained named "2.0".

### 2. App Store Connect allows only one editable version per platform

Creating a separate "2.0.2" version while the rejected "2.0" record existed
failed:

```text
POST /v1/appStoreVersions -> 409
"You cannot create a new version of the App in the current state."
```

This was the first error in submit run `52429824219`. No listing data or build
assignment had been changed before that failure.

### 3. A version with an uploaded build cannot be deleted

Deleting the pulled record and recreating it was also impossible. Once the
record was back in `DEVELOPER_REJECTED` state, the guarded delete attempt
reached the actual delete call and App Store Connect rejected it:

```text
DELETE /v1/appStoreVersions/{id} -> 409 STATE_ERROR
"A version cannot be deleted if any build has been uploaded for the platform."
```

See delete run `52432869291`. Build 102 had been uploaded for the platform, so
the 2.0 record could not be deleted through the API. The App Store Connect web
UI likewise offered no delete control for it.

**Delete-and-recreate is therefore a dead end for any version that has ever
received an uploaded build.**

### 4. A draft submission changed the version's apparent state

While looking for a delete control in App Store Connect, tapping **Add for
Review** placed version 2.0 in a review submission that was never submitted.
While it sat in that draft, the API reported the version's `appStoreState` as
`READY_FOR_REVIEW`, not its underlying `DEVELOPER_REJECTED` state.

That state distortion mattered because the delete script deliberately required
`DEVELOPER_REJECTED` before it would issue a delete. Its first run,
`52431107108`, aborted by design and changed nothing.

Removing the version from the draft exposed two App Store Connect API details:

- `PATCH /v1/reviewSubmissions/{id}` with `canceled: true` only cancels a
  submission that has actually been submitted. On a never-submitted draft it
  returns 409, "Resource is not in cancellable state."
- The correct operation for a draft item is
  `DELETE /v1/reviewSubmissionItems/{item_id}`.

There was also a read-side trap: listing a review submission's items did not
populate each item's `appStoreVersion` relationship. Without
`?include=appStoreVersion`, the holder of version 2.0 could not be positively
identified, so the first cancellation run (`52431707308`) was a no-op false
negative. After fixing the read, run `52432751353` removed the item from draft
submission `ac0cfbb4-26ec-4d75-91b1-e50534417890`; the version then read
`DEVELOPER_REJECTED` again.

### 5. The working route was to rename and reuse the rejected record

A rejected App Store version record remains editable. The successful route was
to change that same record's `versionString` from **2.0** to **2.0.2**, rather
than trying to delete or replace the record.

The guarded `asc-rename-version.yml` workflow performed the rename in run
`52439709449`. The normal submit workflow, `asc-submit-app-store.yml`, then
found the existing 2.0.2 record in run `52439836422`, synced the listing from
this repository, replaced build 102 with build 107, confirmed export
compliance, and submitted the version for review.

## Tooling changes made along the way

Two repository fixes were needed before the final submission could be verified
cleanly:

- `scripts/asc/upload_photo_recipes_listing.py` now recognizes the iPhone Duo
  screenshot families. Those frames are validated but never uploaded; the old
  guard treated them as unexpected iPhone screenshots and stopped the listing
  sync. Shipped in `bc272ef`.
- `docs/asc/check_copy.py` now validates the current 2.0 listing headlines
  instead of the retired screenshot set.
- `docs/asc/metadata/en-US/whatsnew.txt` and the matching block in
  `docs/asc/LISTING.md` were refined for the actual 2.0.2 contents. Shipped in
  `9bc0c56`.

Guarded one-purpose workflows for cancelling the draft item, attempting the
version delete, and renaming the version were also added during the diagnosis.
Their state checks prevented two incorrect mutations: the delete script refused
to act while the draft made the version appear as `READY_FOR_REVIEW`, and the
cancellation script refused to act until the draft's sole item was positively
matched to version 2.0.

## A non-issue that looked like a hang

The successful submit run spent about 31 minutes in GitHub's pre-queue state
with no jobs created, even though GitHub's status page reported all systems
operational. It then started and completed cleanly in under a minute. A queued
workflow run with zero jobs for that long is not, by itself, evidence that the
submission has failed.

## Next-time runbook

When the phone-verified build's version string differs from a pulled version's
string:

1. Do **not** plan to delete the pulled version if any build has been uploaded
   for the platform.
2. Remove the pulled version from any unsubmitted draft review submission
   before trusting its API `appStoreState`.
3. Rename the rejected version record to the build's exact version string.
4. Dispatch `asc-submit-app-store.yml` with that version string, the verified
   build number, and `sync_listing=true`.
5. Verify the result with an independent `asc-status` read-back: version
   string, attached build, and review state must all match the intended
   submission.

In short: **rename and reuse the rejected record; do not delete and recreate
it.**
