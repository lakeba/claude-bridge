-- Claude Bridge relay: lets two paired Macs pass encrypted messages and files.
-- Each Claude Bridge signs in anonymously; auth.uid() is that Mac's device id.
-- Everything the Macs send each other is encrypted on the Macs: the relay stores ciphertext,
-- public keys, sizes and times, never content.

create table public.relay_devices (
  id         uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  name       text not null,
  public_key text not null,
  app_version text,
  last_seen  timestamptz not null default now()
);
alter table public.relay_devices enable row level security;
create policy "relay_devices: own" on public.relay_devices for all
  using (id = auth.uid()) with check (id = auth.uid());

create table public.pairs (
  id         uuid primary key default gen_random_uuid(),
  device_a   uuid not null references public.relay_devices (id) on delete cascade,
  device_b   uuid not null references public.relay_devices (id) on delete cascade,
  created_at timestamptz not null default now(),
  revoked_at timestamptz
);
alter table public.pairs enable row level security;
create policy "pairs: members read" on public.pairs for select
  using (auth.uid() in (device_a, device_b));
create policy "pairs: members revoke" on public.pairs for update
  using (auth.uid() in (device_a, device_b)) with check (auth.uid() in (device_a, device_b));

-- Paired devices can see each other's name, key and last seen.
create policy "relay_devices: paired read" on public.relay_devices for select using (
  exists (select 1 from public.pairs p where p.revoked_at is null
          and ((p.device_a = auth.uid() and p.device_b = relay_devices.id)
            or (p.device_b = auth.uid() and p.device_a = relay_devices.id))));

-- Invites are reached only through the functions below: the id is the capability, so the
-- table itself is never listable.
create table public.invites (
  id           text primary key,
  inviter      uuid not null default auth.uid() references public.relay_devices (id) on delete cascade,
  inviter_name text not null,
  inviter_key  text not null,
  expires_at   timestamptz not null,
  status       text not null default 'open' check (status in ('open','claimed','allowed','paired','burned')),
  claimer      uuid references public.relay_devices (id) on delete cascade,
  claimer_name text,
  claimer_key  text,
  proof        text,
  pair_id      uuid references public.pairs (id),
  created_at   timestamptz not null default now()
);
alter table public.invites enable row level security;
create policy "invites: inviter all" on public.invites for all
  using (inviter = auth.uid()) with check (inviter = auth.uid());

-- The claimer reads an open invite by id.
create function public.get_invite(invite_id text)
returns table (inviter uuid, inviter_name text, inviter_key text, status text, expires_at timestamptz, pair_id uuid)
language sql security definer set search_path = public as $$
  select i.inviter, i.inviter_name, i.inviter_key, i.status, i.expires_at, i.pair_id from public.invites i
  where i.id = invite_id and i.expires_at > now()
    and (i.status = 'open' or i.claimer = auth.uid());
$$;

-- The claimer answers with its key and a proof that it holds the link's secret.
create function public.claim_invite(invite_id text, key text, name text, proof text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update public.invites set status = 'claimed', claimer = auth.uid(), claimer_key = key,
         claimer_name = name, proof = claim_invite.proof
   where id = invite_id and status = 'open' and expires_at > now() and inviter <> auth.uid();
  return found;
end $$;

-- The claimer finishes once the inviter allowed it and the right code was typed.
create function public.complete_pairing(invite_id text)
returns uuid language plpgsql security definer set search_path = public as $$
declare i public.invites; new_id uuid;
begin
  select * into i from public.invites where id = invite_id for update;
  if i.id is null or i.claimer <> auth.uid() or i.status <> 'allowed' or i.expires_at < now() then
    return null;
  end if;
  insert into public.pairs (device_a, device_b) values (i.inviter, i.claimer) returning id into new_id;
  update public.invites set status = 'paired', pair_id = new_id where id = invite_id;
  return new_id;
end $$;

-- The claimer gives up after too many wrong codes.
create function public.burn_invite(invite_id text)
returns void language sql security definer set search_path = public as $$
  update public.invites set status = 'burned' where id = invite_id and claimer = auth.uid();
$$;

-- Encrypted messages between paired devices.
create table public.messages (
  id         bigserial primary key,
  pair_id    uuid not null references public.pairs (id) on delete cascade,
  sender     uuid not null default auth.uid(),
  recipient  uuid not null,
  body       text not null,
  created_at timestamptz not null default now()
);
create index messages_recipient on public.messages (recipient, id);
alter table public.messages enable row level security;
create policy "messages: send to peer" on public.messages for insert with check (
  sender = auth.uid() and exists (select 1 from public.pairs p where p.id = pair_id and p.revoked_at is null
    and ((p.device_a = auth.uid() and p.device_b = recipient) or (p.device_b = auth.uid() and p.device_a = recipient))));
create policy "messages: read own" on public.messages for select using (recipient = auth.uid());
create policy "messages: delete own" on public.messages for delete using (recipient = auth.uid() or sender = auth.uid());

-- Encrypted pieces of a transfer: transfers/<pair id>/<transfer id>/<n>
insert into storage.buckets (id, name, public, file_size_limit) values ('transfers', 'transfers', false, 8388608)
  on conflict (id) do nothing;
create policy "transfers: pair members" on storage.objects for all using (
  bucket_id = 'transfers' and exists (select 1 from public.pairs p
    where p.id::text = (storage.foldername(name))[1] and p.revoked_at is null and auth.uid() in (p.device_a, p.device_b)))
  with check (
  bucket_id = 'transfers' and exists (select 1 from public.pairs p
    where p.id::text = (storage.foldername(name))[1] and p.revoked_at is null and auth.uid() in (p.device_a, p.device_b)));

grant execute on function public.get_invite, public.claim_invite, public.complete_pairing, public.burn_invite to authenticated;
revoke execute on function public.get_invite, public.claim_invite, public.complete_pairing, public.burn_invite from anon, public;
