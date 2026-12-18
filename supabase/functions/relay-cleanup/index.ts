// Daily relay cleanup, called by pg_cron (see migrations/20261218120000_cleanup.sql).
// Deletes transfer files older than a week through the Storage API, then old rows.
// It takes no input and only removes expired data, so it needs no caller token.
import { createClient } from "npm:@supabase/supabase-js@2";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

Deno.serve(async () => {
  const { data: files, error } = await db.rpc("relay_old_files", { days: 7 });
  if (error) return new Response(error.message, { status: 500 });
  const names = (files as { name: string }[]).map((f) => f.name);
  for (let i = 0; i < names.length; i += 100) {
    const { error: e } = await db.storage.from("transfers").remove(names.slice(i, i + 100));
    if (e) return new Response(e.message, { status: 500 });
  }
  const { data: rows, error: e2 } = await db.rpc("relay_cleanup");
  if (e2) return new Response(e2.message, { status: 500 });
  return Response.json({ files: names.length, ...rows });
});
