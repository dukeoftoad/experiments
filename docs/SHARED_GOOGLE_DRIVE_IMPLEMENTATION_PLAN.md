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
