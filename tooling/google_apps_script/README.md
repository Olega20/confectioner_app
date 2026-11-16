# Google Sheets diagnostic log endpoint

This Apps Script endpoint stores diagnostic events in a Google Sheet owned by the account that deploys the script. It is an optional telemetry channel; the app's SQLite journal remains the source of truth and sync must never depend on Google being reachable.

## Deploy in your personal Google account

1. Create a Google spreadsheet for RMK diagnostics.
2. Open **Extensions → Apps Script**.
3. Replace the editor contents with `Code.gs` from this folder.
4. In **Project Settings → Script Properties**, add:
   - `SPREADSHEET_ID`: the ID between `/d/` and `/edit` in the spreadsheet URL.
   - `LOG_SHARED_SECRET`: a long random value (at least 32 random bytes).
5. Select **Deploy → New deployment → Web app**.
6. Set **Execute as: Me**. Set access to the narrowest audience compatible with the mobile client (the client cannot sign in to a personal Google account interactively). Deploy and copy the Web app URL.
7. Share the spreadsheet with colleagues only if they need to inspect logs.

Do not commit the secret or put it in a public issue. A secret embedded in an APK can be extracted, so it is a deterrent against casual abuse, not strong authentication. Send only diagnostic metadata; never send MoySklad tokens, passwords, customer personal data, or full business payloads.

## Request format

The endpoint accepts one event or a batch of up to 50 events:

```json
{
  "secret": "configured-script-property",
  "events": [{
    "event_id": "uuid-v4",
    "event_time": "2026-11-16T10:00:00Z",
    "device_id": "anonymous-install-id",
    "app_version": "1.1.2+4",
    "record_id": "123",
    "work_date": "2026-11-16",
    "operation": "writeoff",
    "warehouse_id": "warehouse-id",
    "warehouse_name": "Main warehouse",
    "stage": "create",
    "error_code": "SYNC_TEMPORARY_NETWORK",
    "message": "Could not connect to MoySklad",
    "technical_details": "HTTP 503"
  }]
}
```

The script validates event IDs, limits batch size and field lengths, serializes concurrent writes with `LockService`, deduplicates event IDs already present in the sheet, sanitizes spreadsheet formula prefixes, and writes rows in batches. Apps Script execution quotas and Google Sheets limits still apply. The Flutter client should queue events locally in SQLite, upload in batches, and retain them when the endpoint is unavailable.

## Connecting the APK

The web app URL is created only after deployment. Add that exact URL to the app's build-time configuration in a later integration change; do not guess or hardcode an undeployed URL. Keep the shared secret out of Git and CI logs.