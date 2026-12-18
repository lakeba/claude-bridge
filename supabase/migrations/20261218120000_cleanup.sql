-- Claude Bridge relay: daily cleanup, so abandoned data doesn't pile up.
-- pg_cron calls the relay-cleanup Edge Function once a day; the function deletes old transfer
-- files through the Storage API (Supabase doesn't allow deleting them with SQL), then calls
-- relay_cleanup() below for the tables.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Transfer files older than `days`, for the Edge Function to delete.
create or replace function public.relay_old_files(days int default 7)
returns table (name text)
language sql security definer set search_path = '' as $$
  select o.name from storage.objects o
  where o.bucket_id = 'transfers' and o.created_at < now() - make_interval(days => days);
$$;

-- Deletes what no one will use again, and returns how many of each.
create or replace function public.relay_cleanup()
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare inv int; msg int; prs int; usr int;
begin
  -- Invites a day after they expired.
  delete from public.invites where expires_at < now() - interval '1 day';
  get diagnostics inv = row_count;
  -- Messages never picked up within a week (transfers expire with their files).
  delete from public.messages where created_at < now() - interval '7 days';
  get diagnostics msg = row_count;
  -- Pairs revoked over a month ago.
  delete from public.invites where pair_id in (select id from public.pairs where revoked_at < now() - interval '30 days');
  delete from public.pairs where revoked_at < now() - interval '30 days';
  get diagnostics prs = row_count;
  -- Anonymous sign-ins that never became a relay device (abandoned pairing) after two days,
  -- and devices with no live pair that haven't been seen for 90 days. Deleting the user
  -- deletes its device, pairs and invites too.
  delete from auth.users u
  where u.is_anonymous and (
    (u.created_at < now() - interval '2 days' and not exists (select 1 from public.relay_devices d where d.id = u.id))
    or exists (select 1 from public.relay_devices d where d.id = u.id and d.last_seen < now() - interval '90 days'
               and not exists (select 1 from public.pairs p where (p.device_a = d.id or p.device_b = d.id) and p.revoked_at is null)));
  get diagnostics usr = row_count;
  return jsonb_build_object('invites', inv, 'messages', msg, 'revoked_pairs', prs, 'users', usr);
end;
$$;

revoke all on function public.relay_old_files(int) from public, anon, authenticated;
revoke all on function public.relay_cleanup() from public, anon, authenticated;
grant execute on function public.relay_old_files(int) to service_role;
grant execute on function public.relay_cleanup() to service_role;

-- Every day at 03:17 UTC.
select cron.schedule('relay-cleanup', '17 3 * * *', $$
  select net.http_post(
    url := 'https://lbkfmkfbytreuuppqxxc.supabase.co/functions/v1/relay-cleanup',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{}'::jsonb)
$$);
