-- Claude Bridge: who uses the app, and who has Pro.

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

-- Subscription state, written only by the Paddle webhook (service role). Users can read their own.
create table public.subscriptions (
  user_id                uuid primary key references auth.users (id) on delete cascade,
  status                 text not null,             -- Paddle: active, trialing, past_due, paused, canceled
  plan                   text not null default 'pro',
  current_period_end     timestamptz,
  paddle_customer_id     text,
  paddle_subscription_id text unique,
  updated_at             timestamptz not null default now()
);
alter table public.subscriptions enable row level security;
create policy "subscriptions: read own" on public.subscriptions for select using (auth.uid() = user_id);

-- Webhook deliveries already handled (Paddle retries; each event is applied once).
create table public.paddle_events (
  event_id    text primary key,
  event_type  text not null,
  received_at timestamptz not null default now()
);
alter table public.paddle_events enable row level security;

-- Pro while the subscription is active or trialing, and for 3 days of grace while a payment is retried.
create or replace function public.is_pro(uid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.subscriptions s
    where s.user_id = uid
      and (s.status in ('active', 'trialing')
           or (s.status = 'past_due' and coalesce(s.current_period_end, now()) > now() - interval '3 days'))
  );
$$;

-- Manual grants (you, testers, lifetime licences): insert a row with status 'active' and plan 'lifetime'.
