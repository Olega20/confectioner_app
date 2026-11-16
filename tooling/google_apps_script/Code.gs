const MAX_BATCH_SIZE = 50;
const LOG_SHEET_NAME = 'Logs';
const HEADERS = [
  'event_id',
  'received_at',
  'event_time',
  'device_id',
  'app_version',
  'record_id',
  'work_date',
  'operation',
  'warehouse_id',
  'warehouse_name',
  'stage',
  'error_code',
  'message',
  'technical_details'
];

function doPost(e) {
  let lock;
  try {
    const payload = JSON.parse((e && e.postData && e.postData.contents) || '{}');
    const properties = PropertiesService.getScriptProperties();
    const expectedSecret = properties.getProperty('LOG_SHARED_SECRET');
    const spreadsheetId = properties.getProperty('SPREADSHEET_ID');

    if (!expectedSecret || !spreadsheetId || payload.secret !== expectedSecret) {
      return jsonOutput({ ok: false, error: 'unauthorized' });
    }

    const events = Array.isArray(payload.events)
      ? payload.events.slice(0, MAX_BATCH_SIZE)
      : (payload.event ? [payload.event] : []);
    if (!events.length) {
      return jsonOutput({ ok: false, error: 'empty_batch' });
    }

    lock = LockService.getScriptLock();
    lock.waitLock(10000);

    const spreadsheet = SpreadsheetApp.openById(spreadsheetId);
    const sheet = spreadsheet.getSheetByName(LOG_SHEET_NAME) ||
      spreadsheet.insertSheet(LOG_SHEET_NAME);
    if (sheet.getLastRow() === 0) {
      sheet.getRange(1, 1, 1, HEADERS.length).setValues([HEADERS]);
      sheet.setFrozenRows(1);
    }

    const rows = [];
    const seenInBatch = new Set();
    let duplicates = 0;
    for (const event of events) {
      if (!event || typeof event !== 'object') continue;
      const eventId = safeText(event.event_id, 100);
      if (!eventId) continue;
      const existing = sheet.getRange(2, 1, Math.max(sheet.getLastRow() - 1, 1), 1)
        .createTextFinder(eventId)
        .matchEntireCell(true)
        .findNext();
      if (existing || seenInBatch.has(eventId)) {
        duplicates++;
        continue;
      }
      seenInBatch.add(eventId);
      rows.push([
        eventId,
        new Date().toISOString(),
        safeText(event.event_time, 40),
        safeText(event.device_id, 100),
        safeText(event.app_version, 40),
        safeText(event.record_id, 40),
        safeText(event.work_date, 20),
        safeText(event.operation, 80),
        safeText(event.warehouse_id, 100),
        safeText(event.warehouse_name, 160),
        safeText(event.stage, 80),
        safeText(event.error_code, 100),
        safeText(event.message, 500),
        safeText(event.technical_details, 4000)
      ]);
    }

    if (rows.length) {
      sheet.getRange(sheet.getLastRow() + 1, 1, rows.length, HEADERS.length)
        .setValues(rows);
      SpreadsheetApp.flush();
    }
    return jsonOutput({
      ok: true,
      accepted: rows.length,
      duplicates: duplicates,
      ignored: events.length - rows.length - duplicates
    });
  } catch (error) {
    return jsonOutput({
      ok: false,
      error: 'server_error',
      details: safeText(error && error.message, 500)
    });
  } finally {
    if (lock && lock.hasLock()) lock.releaseLock();
  }
}

function safeText(value, maxLength) {
  if (value === null || value === undefined) return '';
  let text = String(value).replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '');
  text = text.slice(0, maxLength);
  // Prevent spreadsheet formula injection from diagnostic text.
  if (/^[=+\-@]/.test(text)) text = "'" + text;
  return text;
}

function jsonOutput(value) {
  return ContentService
    .createTextOutput(JSON.stringify(value))
    .setMimeType(ContentService.MimeType.JSON);
}
