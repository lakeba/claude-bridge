-- Claude Bridge: optional sign-in, so the project knows which Macs and versions use the app.

-- One row per Mac a signed-in user runs the app on ("so we know our users").
create table public.devices (
  user_id     uuid not null references auth.users (id) on delete cascade,
  device_id   text not null,
  app_version text,
  os_version  text,
  first_seen  timestamptz not null default now(),
  last_seen   timestamptz not null default now(),
  primary key (user_id, device_id)
);
alter table public.devices enable row level security;
create policy "devices: read own"   on public.devices for select using (auth.uid() = user_id);
create policy "devices: insert own" on public.devices for insert with check (auth.uid() = user_id);
create policy "devices: update own" on public.devices for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
