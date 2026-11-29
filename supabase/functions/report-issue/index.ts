import { serve } from 'https://deno.land/std@0.168.0/http/server.ts';
import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { validateReport } from './validate.ts';

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, content-type, apikey, x-client-info',
};

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, 'Content-Type': 'application/json' },
  });
}

/** Signed-in caller's id from the bearer JWT, or null for anon-key callers. */
async function callerId(
  // deno-lint-ignore no-explicit-any
  supabase: SupabaseClient<any, any, any>,
  req: Request,
): Promise<string | null> {
  const auth = req.headers.get('authorization') ?? '';
  const token = auth.replace(/^Bearer\s+/i, '').trim();
  if (!token || token === Deno.env.get('SUPABASE_ANON_KEY')) return null;
  const { data, error } = await supabase.auth.getUser(token);
  if (error || !data?.user) return null;
  return data.user.id;
}

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response(null, { headers: CORS_HEADERS });
  }
  if (req.method !== 'POST') {
    return json({ error: 'Method not allowed' }, 405);
  }

  try {
    const body = await req.json().catch(() => null);
    if (!body || typeof body !== 'object') {
      return json({ error: 'Invalid JSON' }, 400);
    }

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL') ?? '',
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '',
    );

    const userId = await callerId(supabase, req);
    const result = validateReport(body as Record<string, unknown>, userId);
    if (!result.ok) {
      return json({ error: result.error }, result.status);
    }

    // Photo paths must exist in storage (uploaded by the caller beforehand).
    if (result.row.photo_paths.length > 0) {
      const folder = `${userId}/reports`;
      const { data: files, error: listError } = await supabase.storage
        .from('user-uploads')
        .list(folder, { limit: 1000 });
      if (listError) {
        console.error('storage list error:', listError);
        return json({ error: 'Failed to verify photos' }, 500);
      }
      const existing = new Set((files ?? []).map((f) => `${folder}/${f.name}`));
      if (!result.row.photo_paths.every((p) => existing.has(p))) {
        return json({ error: 'Photo not found' }, 400);
      }
    }

    const { data, error } = await supabase
      .from('product_reports')
      .insert(result.row)
      .select('id')
      .single();

    if (error) {
      console.error('DB insert error:', error);
      return json({ error: 'Failed to save report' }, 500);
    }

    return json({ success: true, id: data?.id ?? null }, 200);
  } catch (e) {
    console.error('report-issue error:', e);
    return json({ error: 'Internal error' }, 500);
  }
});
