import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { validateReport } from './validate.ts';

const UID = '11111111-1111-1111-1111-111111111111';

const legacy = {
  barcode: '123',
  productName: 'Gummies',
  currentResult: 'halal',
  expectedResult: 'haram',
};

Deno.test('legacy request without note is accepted (old app versions)', () => {
  const r = validateReport({ ...legacy }, null);
  assertEquals(r.ok, true);
  if (r.ok) {
    assertEquals(r.row.note, null);
    assertEquals(r.row.photo_paths, []);
    assertEquals(r.row.user_id, null);
  }
});

Deno.test('missing fields rejected', () => {
  const r = validateReport({ barcode: '123' }, null);
  assertEquals(r.ok, false);
});

Deno.test('invalid verdict rejected', () => {
  const r = validateReport({ ...legacy, expectedResult: 'maybe' }, null);
  assertEquals(r.ok, false);
});

Deno.test('not_halal normalized to haram', () => {
  const r = validateReport({ ...legacy, expectedResult: 'not-halal' }, null);
  assertEquals(r.ok && r.row.expected_result, 'haram');
});

Deno.test('suspicious and requires_cert accepted', () => {
  for (const v of ['suspicious', 'requires_cert']) {
    const r = validateReport(
      { ...legacy, expectedResult: v, clientVersion: '1.3.27', note: 'Contains gelatin per label' },
      null,
    );
    assertEquals(r.ok, true);
  }
});

Deno.test('current client without note is rejected', () => {
  const r = validateReport({ ...legacy, clientVersion: '1.3.27' }, null);
  assertEquals(r.ok, false);
  if (!r.ok) assertEquals(r.status, 400);
});

Deno.test('current client with short note is rejected', () => {
  const r = validateReport({ ...legacy, clientVersion: '1.3.27', note: '  short  ' }, null);
  assertEquals(r.ok, false);
});

Deno.test('photos require sign-in', () => {
  const r = validateReport(
    { ...legacy, note: 'Label shows pork gelatin', photoPaths: [`${UID}/reports/a.jpg`] },
    null,
  );
  assertEquals(r.ok, false);
  if (!r.ok) assertEquals(r.status, 401);
});

Deno.test('photos of another user are rejected', () => {
  const r = validateReport(
    { ...legacy, note: 'Label shows pork gelatin', photoPaths: ['someone-else/reports/a.jpg'] },
    UID,
  );
  assertEquals(r.ok, false);
});

Deno.test('path traversal rejected', () => {
  const r = validateReport(
    { ...legacy, note: 'Label shows pork gelatin', photoPaths: [`${UID}/reports/../x.jpg`] },
    UID,
  );
  assertEquals(r.ok, false);
});

Deno.test('more than 3 photos rejected', () => {
  const photoPaths = [1, 2, 3, 4].map((n) => `${UID}/reports/${n}.jpg`);
  const r = validateReport({ ...legacy, note: 'Label shows pork gelatin', photoPaths }, UID);
  assertEquals(r.ok, false);
});

Deno.test('signed-in user with own photos accepted', () => {
  const photoPaths = [`${UID}/reports/1.jpg`, `${UID}/reports/2.jpg`];
  const r = validateReport(
    { ...legacy, note: 'Label shows pork gelatin', photoPaths, clientVersion: '1.3.27' },
    UID,
  );
  assertEquals(r.ok, true);
  if (r.ok) {
    assertEquals(r.row.photo_paths, photoPaths);
    assertEquals(r.row.user_id, UID);
    assertEquals(r.row.client_version, '1.3.27');
  }
});
