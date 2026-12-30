# Shared Google Drive Mornye Folder — Implementation Plan

## Objective

Make the owner's shared `Mornye` Google Drive folder visible and usable by a recipient who signs in with their own Google account. The recipient currently sees the shared folder's track count (293) in Cloud Storage, but the shared folder does not appear in the Mornye network browser / other app pages.

The recipient has no separate personal `Mornye` folder. Upload-to-folder currently works and is explicitly out of scope.

## Baseline

- Repository: `dukeoftoad/experiments`
- Base branch: `main`
- Baseline commit: `c5c832baa73f7e492664bb6124aeede449ac5acfaef15a8a4bf7df7c43c08193`
- Target: Android only. No AAB or desktop work.

## Working diagnosis to verify before changing code

Cloud Storage's folder-count path calls `DriveService.ensureFolder()`, then counts children using the resolved folder ID. The connected recipient account can therefore access the shared folder sufficiently for this path to report its track count.

The network browser appears to build its root listing from the literal Drive `root` rather than from the already configured `driveFolderId`. The shared folder is not a child of the recipient's My Drive root, so it is omitted from that listing. Confirm this against current code and call paths before implementing. Do not assume the diagnosis is proven solely by the UI symptom.

Also verify whether `ensureFolder()` resolves and persists the shared folder ID, whether connection registration has completed before the browser lists, and whether the app's Drive list query handles shared-drive / shared-item semantics appropriately. Do not add `sharedWithMe` querying if the existing known folder ID is sufficient; avoid redundant discovery architecture.

## Required implementation sequence

### Phase 1 — Reproduce and prove the root cause

1. Trace the exact code path that produces the Cloud Storage folder count and record the resolved folder ID flow.
2. Trace Drive connection registration and the network browser's initial/root listing.
3. Confirm whether the browser drops or ignores the configured shared `driveFolderId`.
4. Inspect Drive API query flags and pagination for shared folder listing.
5. Add focused regression tests for the confirmed failure before or alongside the fix.

### Phase 2 — Fix browser root integration

1. Reuse the already authorized, configured shared Mornye folder ID when building the browser's root entries.
2. Make the shared Mornye folder visible and navigable without hiding the recipient's normal Drive root contents.
3. Avoid duplicate entries when the same folder is already present.
4. Ensure navigation inside the folder uses its actual Drive ID, not a guessed path or folder name.
5. Keep behavior safe when the folder ID is absent, stale, deleted, or permission has been revoked.

### Phase 3 — Verify Library ingestion

1. Verify the existing Add to Library flow can register the shared folder as a source.
2. Verify recursive traversal of subfolders, pagination, and audio filtering.
3. Persist the actual Drive file IDs and source metadata required for later playback.
4. Ensure scan results and errors are visible; do not silently treat permission failures as empty folders.
5. Do not conflate the Cloud Storage upload-history mapping table with a general shared-folder library index.

### Phase 4 — Verify streaming

1. Use the recipient's OAuth session for media requests.
2. Verify actual shared audio file IDs are used for playback.
3. Verify byte-range / seeking behavior if supported by the current implementation.
4. Surface 403, 404, token-expiry, and revoked-access errors accurately.
5. Do not download full files as a workaround unless the existing architecture requires it.

### Phase 5 — Android validation

Test with two different Google accounts:
- Owner shares the existing Mornye folder with recipient.
- Recipient signs into Mornye using recipient account only.
- Shared Mornye folder appears in the Mornye Drive browser.
- Folder opens and lists tracks and nested folders.
- Add to Library indexes the shared tracks.
- Shared tracks play; seeking works where supported.
- Recipient's upload-to-own-configured-folder behavior remains unchanged.
- Revoked access / deleted folder produces a clear error.
- Existing personal Drive root entries remain accessible.

## Explicit non-goals / protected behavior

Do not change:
- Existing upload-to-folder or Auto-push behavior.
- OAuth scopes unless a concrete failing API response proves additional permission is necessary.
- Owner's Drive files or permissions.
- Drive storage quota reporting.
- Existing cloud-track records or local library records except where a tested migration is essential.
- SMB / WebDAV behavior.
- Desktop builds or release packaging. Android only; no AAB request.

## Engineering and commit instructions for AI agents

This plan is the source of truth for this PR. Follow it in order; do not jump to speculative refactors.

1. Before each work run, inspect the current branch, latest commit, working tree / PR diff, and relevant tests. Continue from the current state; never overwrite or revert earlier valid work.
2. Re-verify the diagnosis against code before applying a fix. If evidence contradicts it, update this plan and explain the evidence in the PR before proceeding.
3. Work in small, reviewable increments. **Every completed implementation or test run that changes files must create and push a commit before ending that run.** Do not leave successful work uncommitted. Use descriptive conventional commit messages. A no-change diagnostic run does not require an empty commit; record its findings in the PR instead.
4. Each commit must contain only the coherent task completed in that run (for example: regression test, browser fix, scanner fix, streaming fix, validation).
5. Run focused tests after each change, then broader relevant tests and static analysis. Record exact commands and outcomes in the PR.
6. Do not claim a test passed unless it was actually run. Do not claim Android validation unless a real Android build/device test was completed.
7. Keep this PR scoped to the shared-folder issue. No unrelated cleanup, dependency upgrades, signing changes, or release workflow changes.
8. Update this document and the PR description if implementation findings change the diagnosis or scope.
9. Do not merge the PR. Report commits, changed files, tests, and remaining limitations.

## Definition of done

The recipient can see, open, scan, and stream tracks from the owner's shared Mornye folder while signed in with their own Google account; existing upload behavior and ordinary Drive browsing remain intact; automated regression tests cover the root-listing and shared-folder behavior; all work is committed in reviewable increments.


## Phase 1 completion — root cause verified

**Status: complete.** No production code was changed in Phase 1.

### Confirmed primary defect

The shared folder ID is already found and used by the Cloud Storage count:

- `lib/services/drive/drive_api.dart:346-369`: `findFolder()` searches for a folder by name and MIME type, first using the `createdBy=mornye` app property and then falling back to a name-only query. It does not require the folder to be a child of the recipient's `root`. This allows the recipient's account to resolve the directly shared `Mornye` folder.
- `lib/services/drive/drive_service.dart:437-476`: `ensureFolder()` verifies/reuses the saved folder ID or resolves it with `findFolder()`, persists it, and registers a Drive network connection containing that ID.
- `lib/services/drive/drive_service.dart:493-496`: `folderTrackCount()` calls `ensureFolder()` and counts children using the returned folder ID. This explains why Cloud Storage can show 293 tracks from the shared folder.

The browser path then discards that known folder identity:

- `lib/services/network_storage_service.dart:115,124,192-215`: `NetworkConnection` has a `driveFolderId` field and serializes/deserializes it.
- `lib/services/drive/drive_service.dart:685-700`: `_registerConnection()` saves the Google Drive connection with `driveFolderId: _folderId`.
- `lib/services/network_storage_service.dart:882-916`: `_listDrive()` chooses `'root'` whenever the browser path is empty: `final folderId = path.isEmpty ? 'root' : driveFileIdOf(path);`. It never consults `c.driveFolderId`.
- `lib/services/network_storage_drive.dart:68-76`: `driveListQuery()` lists only direct children of the supplied parent ID.
- `lib/screens/network_storage_screen.dart:282-309`: the browser loads its initial page through `service.list(connection, widget.path)`; an empty path therefore reaches the hard-coded `root` behavior.

This is a deterministic root-listing mismatch: Cloud Storage counts the shared folder by its resolved ID, but the browser's initial listing asks for the recipient's My Drive root. A folder owned by the sharer is not a child of that recipient root, so it will not appear in that result. Google Drive's API defines `root` as the current user's root and `parents in` as a direct-parent filter; `sharedWithMe = true` is a separate search condition for discovery. See [Drive folder guide](https://developers.google.com/workspace/drive/api/guides/folder), [search query terms](https://developers.google.com/workspace/drive/api/guides/ref-search-terms), and [search files](https://developers.google.com/workspace/drive/api/guides/search-files).

### Secondary registration race

There is also a real timing risk that should be addressed during the implementation:

- On a fresh OAuth connection, `connect()` first awaits `_registerConnection()` before the shared folder ID has necessarily been resolved.
- `_verifyFolderQuietly()` then calls `ensureFolder()`.
- When `ensureFolder()` finds or creates the folder, it saves the ID but calls `unawaited(_registerConnection())` (the existing-ID and newly-created-ID paths).
- `NetworkStorageService.save()` updates a cached connection list only after its queued async write completes; `knownConnections` can return that cached list immediately.
- `NetworkStorageScreen.initState()` uses `knownConnections` without waiting/reloading when it is already populated.

Therefore a first-open browser can transiently hold a Drive connection whose `driveFolderId` is still null or stale. This is secondary to the deterministic `_listDrive()` root bug, but the implementation should make registration awaited/ordered where required and add a regression test for the connection state.

### Downstream paths assessed

- `NetworkStorageScreen._addToLibrary()` already creates a source from the current folder's `network://` path and calls `startSourceScan()`.
- `NetworkLibraryScanner` already traverses folder paths recursively using `NetworkStorageService.list()`.
- Drive paths carry actual file IDs (`<id>~<name>`) and `driveMediaTarget()` uses the file ID for authenticated `alt=media` requests.

These are promising existing mechanisms once the correct shared folder is made navigable. They are **not yet proven end-to-end for the recipient's shared folder**. Phase 2/3/4 must verify scanning, indexing and media reads with a recipient token.

### Test coverage gap and regression-test design

The current tree has no focused test that covers the Google Drive root-listing path from `NetworkConnection.driveFolderId` through `_listDrive()`:

- `test/network_storage_service_test.dart` has no Google Drive listing case.
- `test/network_library_scanner_test.dart` tests recursive traversal against a mocked `NetworkStorageService.list()`; it does not exercise the Drive API transport or configured Drive folder ID.
- `test/network_storage_screen_test.dart` has no shared-Drive browser case.
- Existing Drive-named tests cover upload protocol/journal/wiring, not shared folder discovery.

The first Phase 2 implementation commit must add regression coverage before or with the behavior change. Required assertions:

1. A connection with a known shared `driveFolderId` exposes a navigable `Mornye` entry at the browser root, using that exact folder ID in the path.
2. The recipient's ordinary My Drive root entries remain visible.
3. A shared folder already represented in the root listing is not duplicated.
4. A missing/stale/revoked folder ID produces an explicit, actionable error and does not silently return an empty listing.
5. Once entered, folder listing uses the path's actual folder ID; recursive scan produces source paths retaining the actual Drive file IDs.
6. A fresh connection does not expose a cached `NetworkConnection` with a missing folder ID after `ensureFolder()` has completed.

The current service has no direct injectable Drive HTTP transport. Phase 2 should introduce the smallest test seam needed (prefer a narrowly scoped Drive-list request injection or a pure root-entry builder plus focused service coverage); do not build a broad networking abstraction just for this fix.

### Phase 1 decision

The suspected primary root cause is **confirmed**: the saved shared folder ID is used for counting but ignored by the browser's empty-path listing. The implementation should not start by adding broad `sharedWithMe` discovery or changing OAuth scopes. First expose the already-known folder ID in the existing browser root, preserve normal My Drive listing, and eliminate the registration race. Shortcut handling is a separate conditional case: the current parser filters Google Drive shortcut MIME types; only expand that handling if the real shared-folder flow or regression fixture shows the recipient is navigating a Drive shortcut rather than the original shared folder.

### Phase 1 execution record

- Inspected PR branch at `7fe4c6361326b9124a2f1a4782feb87fd5e0e035` and confirmed its base is current `main` commit `c5c832baa73f7e492664bb6124aeede449ac5acfaef15a8a4bf7df7c43c08193`.
- Read the current Drive API, Drive service, network storage connection/listing, browser, library scanner, and relevant test files on the PR branch.
- No application or test files changed in Phase 1.
- Flutter/Dart tests were not executed: this run used the connected GitHub repository API and did not have a local Flutter checkout/runtime. Do not interpret source inspection as test validation.
- Next: Phase 2 regression test(s), then the smallest browser root integration fix and awaited connection registration.


## Phase 2 implementation — browser root entry and registration ordering

**Implementation committed; automated validation pending.**

- Added `includeDriveManagedFolderAtRoot()` in `network_storage_drive.dart`. It constructs a navigable `<folderId>~Mornye/` entry from the configured folder ID, rejects malformed IDs, preserves ordinary My Drive entries, and avoids duplicating the same Drive ID if it is already listed.
- Updated `NetworkStorageService._listDrive()` to append that known Mornye folder only to the empty-path/root listing. Subfolder listings remain unchanged and continue to use the real folder ID embedded in the path.
- Made restored Drive connection registration awaited during initialization.
- Made connection registration awaited after finding/creating the managed folder and after invalidating a stale folder ID. This prevents callers from relying on a stale cached connection before registration has completed.
- Added focused tests for shared folder visibility in the virtual root, preservation of ordinary root entries, duplicate-ID suppression, and missing/malformed folder IDs.

**Protected path:** No upload, Auto-push, direct-streaming upload, OAuth scope, owner Drive content, quota, or release workflow code was modified.

**Validation:** Source changes and regression tests are committed. Flutter tests were not run in the repository API environment; inspect the PR's GitHub Actions run before treating them as passed. The new tests cover the pure root-entry behavior; full Drive HTTP/browser integration and two-account validation remain in Phase 3–5.


- CI follow-up: run #281 identified a formatting-only failure in the newly added regression test declarations. They have been changed to the repository's multiline test style in a follow-up commit; shard 0 did not reach analysis/tests in run #281. A new PR CI run must validate the formatted commit.


## Phase 3/4 implementation and verification coverage

- Confirmed `NetworkStorageScreen._addToLibrary()` creates a source from the selected folder's exact `network://` path and awaits `startSourceScan()`.
- Confirmed `NetworkLibraryScanner` recursively lists child folders using the same `NetworkStorageService.list()` path and writes each audio track's full `network://` source to its staged library row. Drive path segments encode actual file IDs as `<id>~<name>`.
- Added a scanner regression test using a Google Drive connection fixture. It scans a shared Mornye root and nested album, asserts both folder IDs are used for recursive listing, and checks that the resulting library rows retain the real shared audio file IDs.
- Added Drive transport tests proving that folder listing queries the selected parent ID, listing parsing preserves child folder/file IDs and pagination, and media URL construction targets the actual audio file ID with `alt=media`.
- Confirmed the existing playback proxy obtains the recipient connection, obtains the recipient's Drive Bearer token, sends the requested `Range` header, retries once after a 401 with a refreshed token, and preserves the Drive response's status/range headers. Existing generic proxy tests cover byte-range response behavior; Google documents `files.get?alt=media` as the blob-download method and requires a read-content scope.
- No production scanner or media-proxy changes were made because source inspection did not identify a Phase 3/4 defect requiring changes. Regression tests are the targeted deliverable for this phase.
- Actual recipient-account API and Android playback tests remain required in Phase 5; mocks and source review cannot prove the recipient's current shared permissions or the owner's download restrictions.

**Validation pending:** These tests have been committed but must pass CI before Phase 3/4 can be marked CI-verified.


- Phase 4 additional regression: a local HTTP fixture now verifies Drive media requests attach the recipient's Bearer token, preserve the byte-range header across the one-time 401 token refresh/retry, target the actual file-ID media URL, and return 206 with the expected Content-Range. This validates request construction and auth retry without storing live Google credentials in CI.


**Phase 3/4 completion assessment:** The Drive-specific scanner, path-ID, media-target, and authenticated range/retry regression cases are now present. Production scan and streaming logic were retained because the traced call chain already preserves the selected shared folder ID, recursively enumerates descendants, resolves metadata through the authenticated proxy, and streams media by file ID. CI remains the validation gate. Live two-account permission validation is deliberately reserved for Phase 5.


- CI #284 stopped at the formatter gate: `dart format --output=none --set-exit-if-changed` reported changes in the scanner test, Drive transport test, and Phase 2 storage-service test. No analysis or tests ran. A formatting-only follow-up is being committed and will be checked by a fresh CI run.


- CI #284 identified formatter changes in the Phase 2 service tests and new Phase 3/4 test files. Follow-up commits now use the existing suite's compact test-declaration style for short names and standard wrapped formatting for the authenticated media case; the current run must confirm the formatter gate.


- Formatter follow-up: the compact test declarations now also have compact-body indentation and matching closing `});`; the prior attempt had shortened only the opening declaration.


- Diagnostic CI run #286 passed formatting after formatting in the runner workspace, then `flutter analyze` reported 17 `unnecessary_brace_in_string_interps` infos in the two new Drive test files. No test shards had started before the analyzer failure.
- Applied the exact formatter diff emitted by CI, removed those unnecessary interpolation braces, and restored the original CI formatting gate (temporary formatter instrumentation removed).
- Next standard CI run must validate formatting, analysis, and tests on committed sources.
