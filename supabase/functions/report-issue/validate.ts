// Pure request validation for report-issue (unit-tested in validate_test.ts).
//
// Two request shapes are accepted:
//   * Legacy (app <= 1.3.26): { barcode, productName, currentResult, expectedResult, note? }
//     — note optional, no photos. Kept so shipped apps keep working.
//   * Current: legacy fields + clientVersion and/or photoPaths
//     — note required (>= MIN_NOTE_LENGTH chars after trim); photoPaths must be
//       the caller's own uploads under `{uid}/reports/` and need a signed-in user.

export const MIN_NOTE_LENGTH = 10;
export const MAX_NOTE_LENGTH = 1000;
export const MAX_PHOTOS = 3;

export const EXPECTED_RESULTS = [
  'halal',
  'haram',
  'suspicious',
  'requires_cert',
  'non_food',
  'unknown',
] as const;

export type ExpectedResult = (typeof EXPECTED_RESULTS)[number];

export interface ReportInsert {
  barcode: string;
  product_name: string;
  current_result: string;
  expected_result: ExpectedResult;
  note: string | null;
  photo_paths: string[];
  user_id: string | null;
  client_version: string | null;
}

export type ValidationResult =
  | { ok: true; row: ReportInsert }
  | { ok: false; status: number; error: string };

function normalizeVerdict(raw: unknown): ExpectedResult | null {
  if (typeof raw !== 'string') return null;
  const v = raw.trim().toLowerCase().replace(/-/g, '_');
  const mapped = v === 'not_halal' ? 'haram' : v;
  return (EXPECTED_RESULTS as readonly string[]).includes(mapped)
    ? (mapped as ExpectedResult)
    : null;
}

export function validateReport(
  body: Record<string, unknown>,
  userId: string | null,
): ValidationResult {
  const barcode = typeof body.barcode === 'string' ? body.barcode.trim() : '';
  const currentResult =
    typeof body.currentResult === 'string' ? body.currentResult.trim() : '';
  const expected = normalizeVerdict(body.expectedResult);

  if (!barcode || !currentResult || body.expectedResult == null) {
    return { ok: false, status: 400, error: 'Missing required fields' };
  }
  if (!expected) {
    return { ok: false, status: 400, error: 'Invalid expectedResult' };
  }

  const clientVersion =
    typeof body.clientVersion === 'string' && body.clientVersion.trim()
      ? body.clientVersion.trim().slice(0, 32)
      : null;
  const rawPaths = body.photoPaths;
  const hasPhotos = Array.isArray(rawPaths) && rawPaths.length > 0;
  const isCurrentClient = clientVersion !== null || rawPaths !== undefined;

  const note = typeof body.note === 'string' ? body.note.trim() : '';
  if (isCurrentClient && note.length < MIN_NOTE_LENGTH) {
    return {
      ok: false,
      status: 400,
      error: `Note must be at least ${MIN_NOTE_LENGTH} characters`,
    };
  }

  let photoPaths: string[] = [];
  if (rawPaths !== undefined && !Array.isArray(rawPaths)) {
    return { ok: false, status: 400, error: 'photoPaths must be an array' };
  }
  if (hasPhotos) {
    if (!userId) {
      return { ok: false, status: 401, error: 'Sign in to attach photos' };
    }
    const paths = rawPaths as unknown[];
    if (paths.length > MAX_PHOTOS) {
      return { ok: false, status: 400, error: `At most ${MAX_PHOTOS} photos` };
    }
    const prefix = `${userId}/reports/`;
    for (const p of paths) {
      if (
        typeof p !== 'string' ||
        !p.startsWith(prefix) ||
        p.length === prefix.length ||
        p.slice(prefix.length).includes('/') ||
        p.includes('..') ||
        p.length > 300
      ) {
        return { ok: false, status: 400, error: 'Invalid photo path' };
      }
    }
    photoPaths = paths as string[];
  }

  const productName =
    typeof body.productName === 'string' && body.productName.trim()
      ? body.productName.trim().slice(0, 300)
      : 'Unknown';

  return {
    ok: true,
    row: {
      barcode: barcode.slice(0, 64),
      product_name: productName,
      current_result: currentResult.slice(0, 32),
      expected_result: expected,
      note: note ? note.slice(0, MAX_NOTE_LENGTH) : null,
      photo_paths: photoPaths,
      user_id: userId,
      client_version: clientVersion,
    },
  };
}
