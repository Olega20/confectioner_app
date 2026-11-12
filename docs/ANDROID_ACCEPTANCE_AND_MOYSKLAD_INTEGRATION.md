# Android acceptance and MoySklad integration checklist

This checklist is intentionally separate from automated CI. A green desktop SQLite test run does not prove Android process-death behavior, FilePicker provider compatibility, notification scheduling, or a live MoySklad round trip.

## Android device acceptance

Run on a physical Android device with a disposable test database and a test MoySklad account. Record device model, Android version, app commit, and test date. Never attach access tokens or personal production data to test evidence.

### Recovery lifecycle
- [ ] Create a production record that requires MoySklad synchronization.
- [ ] Start synchronization and force-stop the app at a safe test point while a durable journal marker exists.
- [ ] Relaunch the app; verify startup recovery is attempted and the record reaches a terminal state or retains its marker with a visible error.
- [ ] Background and resume the app; verify recovery retries without duplicate remote documents.
- [ ] Keep the app foregrounded for more than two minutes with a pending marker; verify the periodic retry.
- [ ] Disable network access, trigger recovery, and verify the SQLite marker is retained. Restore connectivity and retry.
- [ ] Verify pending whole-record deletion resumes and local deletion happens only after remote deletion is confirmed.

### Local journal diagnostics
- [ ] Open Settings → Local operation journal.
- [ ] Verify counts for pending sync, reports, record deletions, and operation journal entries.
- [ ] Trigger manual recovery with no network; verify markers remain and an error is shown.
- [ ] Restore network/API access and retry; verify successful entries disappear from the journal.
- [ ] Verify malformed journal entries remain visible and are not silently deleted.

### Backup and restore
- [ ] Export a database backup through Android's system file picker.
- [ ] Export to a document provider and to local device storage.
- [ ] Restore the backup and verify records, templates, reports, and settings.
- [ ] Verify the MoySklad token is not overwritten by restore.
- [ ] Attempt restore while sync is active and while record deletion is pending; verify restore is rejected.
- [ ] Restore a deliberately invalid backup and verify rollback preserves current local data.

### Notifications and background work
- [ ] Grant and deny notification permission; verify both paths remain usable.
- [ ] Schedule pending reminders, reboot the device, and verify expected reminder behavior.
- [ ] Queue a sync, close the app, and verify WorkManager behavior under network availability.
- [ ] Verify notification actions do not duplicate remote documents.

## MoySklad integration (test tenant only)

Use a dedicated test organization, test products/tech cards, and a disposable test employee. Confirm that no production organization or real inventory is affected.

- [ ] Verify authenticated read-only requests for organizations, stores, counterparties, price types, products, and tech cards.
- [ ] Create a single test production document; verify it is posted and linked to the local record.
- [ ] Retry after simulating a lost response; verify externalCode lookup prevents duplicate creation.
- [ ] Update a linked document and verify the original posting state is restored.
- [ ] Delete a linked document and verify unpost/update/repost behavior where applicable.
- [ ] Simulate a remote 404 and verify it is treated as already deleted.
- [ ] Simulate 401/403, timeout, 429, and 5xx responses; verify the journal remains durable and retry behavior is bounded.
- [ ] Verify grouped write-off and processing semantics against a test document before any production use.

## Evidence and release gate

Automated checks must pass on the final commit. Physical-device and live-tenant checks above remain **not executed** until a maintainer with the device and test tenant performs them. Do not mark this checklist complete based on mocked API tests or CI alone.
