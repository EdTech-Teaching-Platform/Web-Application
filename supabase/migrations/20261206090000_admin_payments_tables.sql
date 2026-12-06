-- =====================================================================
-- 20261206090000_admin_payments_tables.sql
--
-- Payments core, part 1 of 4: tables, settings and indexes.
-- Gateway-agnostic: nothing here calls or depends on a payment gateway.
-- The lead's database has no payments, orders, discounts, refunds or payouts
-- tables (F4); every table below is ours and new.
--
-- Tables (RLS on, no policies, no grants to anon / authenticated: RPCs only)
--   payments              one checkout attempt per row; money in INTEGER PAISE;
--                         snapshot columns survive account and series deletion
--   payment_events        webhook / gateway event log, unique (gateway, event_id)
--   discounts             coupons (percentage or fixed)
--   discount_series       which series a "selected_series" coupon applies to
--   discount_events       admin actions on a coupon (history tab)
--   discount_redemptions  reserved -> redeemed | released, one per payment
--   refund_requests       requested -> approved | rejected | cancelled, plus the
--                         gateway outcome (not_started / pending / processed / failed)
--   payouts               educator payouts, record only (no automation)
--
-- platform_settings (lead table) rows, inserted ON CONFLICT DO NOTHING:
--   pay_gst_percent (18, CONFIRM WITH CLIENT), pay_gst_inclusive (true),
--   pay_platform_fee_percent (0 until confirmed), pay_refund_window_days (7),
--   pay_refund_requires_no_attempts (true), pay_pending_order_ttl_minutes (30),
--   pay_currency ("INR")
--
-- Foreign keys to lead tables: ON DELETE SET NULL (people, series) and indexed.
-- No lead table, column, CHECK, trigger, RLS or policy is changed.
--
-- ROLLBACK: scripts/rollback_20261206_admin_payments.sql
-- =====================================================================
set search_path = public, extensions;

do $pre$
declare
  v_problems text[] := '{}';
  v_name text;
begin
  -- dependencies
  foreach v_name in array array['profiles', 'test_series', 'platform_settings', 'audit_logs', 'notifications',
                                'test_series_admin', 'admin_series_enrollments', 'regions', 'user_geo',
                                'institutions', 'account_deletion_requests', 'students'] loop
    if to_regclass('public.' || v_name) is null then v_problems := v_problems || ('missing table ' || v_name); end if;
  end loop;
  if to_regprocedure('public.adm_touch_updated_at()') is null then v_problems := v_problems || 'missing adm_touch_updated_at()'::text; end if;
  if to_regprocedure('public.adm_payments_stub(text)') is null then
    v_problems := v_problems || 'missing adm_payments_stub(text) (20261025120200)'::text;
  end if;
  -- new names must be free (no clash with the lead's schema, F4)
  foreach v_name in array array['payments', 'payment_events', 'discounts', 'discount_series', 'discount_events',
                                'discount_redemptions', 'refund_requests', 'payouts',
                                'adm_payment_code_seq', 'adm_discount_code_seq', 'adm_refund_code_seq', 'adm_payout_code_seq'] loop
    if to_regclass('public.' || v_name) is not null then v_problems := v_problems || ('name in use: ' || v_name); end if;
  end loop;
  if exists (select 1 from public.platform_settings where key like 'pay\_%' escape '\') then
    raise notice 'payments preflight: pay_* settings already exist and are kept as they are';
  end if;
  if cardinality(v_problems) > 0 then
    raise exception 'payments preflight (tables): %', array_to_string(v_problems, '; ');
  end if;
end $pre$;

-- ------------------------------------------------------------- sequences
create sequence public.adm_payment_code_seq start 100001;   -- ORD-100001
create sequence public.adm_discount_code_seq start 1001;    -- DSC-1001
create sequence public.adm_refund_code_seq start 1001;      -- RFD-1001
create sequence public.adm_payout_code_seq start 1001;      -- PO-1001

-- -------------------------------------------------------------- discounts
create table public.discounts (
  id                  uuid primary key default gen_random_uuid(),
  code                text not null unique default ('DSC-' || nextval('public.adm_discount_code_seq')),
  name                text not null check (char_length(btrim(name)) between 2 and 120),
  description         text check (char_length(description) <= 1000),
  coupon_code         text not null unique check (coupon_code ~ '^[A-Z0-9_-]{3,20}$'),
  offer_type          text not null check (offer_type in ('percentage', 'fixed')),
  percent_off         numeric(5,2) check (percent_off > 0 and percent_off <= 100),
  amount_off_paise    integer check (amount_off_paise > 0),
  max_discount_paise  integer check (max_discount_paise > 0),
  min_purchase_paise  integer not null default 0 check (min_purchase_paise >= 0),
  usage_limit         integer check (usage_limit > 0),            -- null = unlimited
  per_user_limit      integer not null default 1 check (per_user_limit > 0),
  starts_at           timestamptz not null default now(),
  expires_at          timestamptz,                                -- null = never
  scope               text not null default 'all_test_series' check (scope in ('all_test_series', 'selected_series')),
  status              text not null default 'active' check (status in ('active', 'inactive', 'archived')),
  archived_at         timestamptz,
  created_by          uuid references public.profiles(id) on delete set null,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  constraint discounts_value_matches_type check (
    (offer_type = 'percentage' and percent_off is not null and amount_off_paise is null)
    or (offer_type = 'fixed' and amount_off_paise is not null and percent_off is null)),
  constraint discounts_cap_only_percent check (max_discount_paise is null or offer_type = 'percentage'),
  constraint discounts_dates check (expires_at is null or expires_at > starts_at)
);
create index discounts_status_idx on public.discounts (status, created_at desc);
create index discounts_created_by_idx on public.discounts (created_by) where created_by is not null;

create table public.discount_series (
  discount_id uuid not null references public.discounts(id) on delete cascade,
  series_id   uuid not null references public.test_series(id) on delete cascade,
  primary key (discount_id, series_id)
);
create index discount_series_series_idx on public.discount_series (series_id);

create table public.discount_events (
  id           uuid primary key default gen_random_uuid(),
  discount_id  uuid not null references public.discounts(id) on delete cascade,
  event_type   text not null check (event_type in ('created', 'edited', 'activated', 'deactivated', 'archived', 'restored')),
  from_status  text,
  to_status    text,
  changes      jsonb,
  note         text,
  actor_id     uuid references public.profiles(id) on delete set null,
  actor_name   text,                                              -- snapshot
  created_at   timestamptz not null default now()
);
create index discount_events_discount_idx on public.discount_events (discount_id, created_at desc);
create index discount_events_actor_idx on public.discount_events (actor_id) where actor_id is not null;
create index discount_events_time_idx on public.discount_events (created_at desc);

-- --------------------------------------------------------------- payments
create table public.payments (
  id                      uuid primary key default gen_random_uuid(),
  order_code              text not null unique default ('ORD-' || nextval('public.adm_payment_code_seq')),
  user_id                 uuid references public.profiles(id) on delete set null,
  series_id               uuid references public.test_series(id) on delete set null,
  -- snapshots: the payment stays readable after the account or series is gone
  student_name            text not null,
  student_email           text not null,
  series_title            text not null,
  price_paise             integer not null check (price_paise > 0),      -- list price at purchase
  access_days             integer check (access_days > 0),               -- null = no expiry
  state_code              text,                                          -- regions.code at purchase (regional analytics)
  educator_id             uuid references public.profiles(id) on delete set null,
  educator_name           text,
  -- gateway (attached later; nothing here depends on which one)
  gateway                 text,
  gateway_order_id        text,
  gateway_payment_id      text,
  status                  text not null default 'pending'
                          check (status in ('created', 'pending', 'paid', 'failed', 'expired', 'partially_refunded', 'refunded')),
  currency                text not null default 'INR',
  base_paise              integer not null check (base_paise >= 0),
  discount_paise          integer not null default 0 check (discount_paise >= 0),
  gst_paise               integer not null default 0 check (gst_paise >= 0),
  total_paise             integer not null check (total_paise > 0),
  gst_percent             numeric(5,2) not null default 0,
  gst_inclusive           boolean not null default true,
  coupon_code             text,
  discount_id             uuid references public.discounts(id) on delete set null,
  method                  text check (method in ('upi', 'card', 'netbanking', 'wallet', 'other')),
  platform_fee_paise      integer not null default 0 check (platform_fee_paise >= 0),
  educator_earning_paise  integer not null default 0 check (educator_earning_paise >= 0),
  failed_reason           text,
  expires_at              timestamptz,
  paid_at                 timestamptz,
  refunded_paise          integer not null default 0 check (refunded_paise >= 0),
  refunded_at             timestamptz,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  constraint payments_amounts check (discount_paise <= base_paise and refunded_paise <= total_paise),
  constraint payments_paid_has_date check (status not in ('paid', 'partially_refunded', 'refunded') or paid_at is not null),
  constraint payments_gateway_pair check (gateway_order_id is null or gateway is not null)
);
create unique index payments_gateway_order_uidx on public.payments (gateway, gateway_order_id) where gateway_order_id is not null;
create unique index payments_gateway_payment_uidx on public.payments (gateway, gateway_payment_id) where gateway_payment_id is not null;
create index payments_user_idx on public.payments (user_id, created_at desc) where user_id is not null;
create index payments_series_idx on public.payments (series_id) where series_id is not null;
create index payments_educator_idx on public.payments (educator_id) where educator_id is not null;
create index payments_discount_idx on public.payments (discount_id) where discount_id is not null;
create index payments_paid_at_idx on public.payments (paid_at) where status in ('paid', 'partially_refunded', 'refunded');
create index payments_created_status_idx on public.payments (created_at, status);
create index payments_pending_expiry_idx on public.payments (expires_at) where status in ('created', 'pending');
create index payments_state_idx on public.payments (state_code, paid_at) where state_code is not null;

create table public.payment_events (
  id            uuid primary key default gen_random_uuid(),
  gateway       text not null,
  event_id      text not null,
  type          text not null,
  payload       jsonb not null default '{}'::jsonb,
  payment_id    uuid references public.payments(id) on delete set null,
  received_at   timestamptz not null default now(),
  processed_at  timestamptz,
  result        jsonb,
  unique (gateway, event_id)
);
create index payment_events_payment_idx on public.payment_events (payment_id, received_at) where payment_id is not null;
create index payment_events_unprocessed_idx on public.payment_events (received_at) where processed_at is null;

-- One reservation per payment; reserved and redeemed both count against the limits.
create table public.discount_redemptions (
  id               uuid primary key default gen_random_uuid(),
  discount_id      uuid not null references public.discounts(id) on delete restrict,   -- discounts are archived, never deleted
  payment_id       uuid references public.payments(id) on delete set null,
  user_id          uuid references public.profiles(id) on delete set null,
  series_id        uuid references public.test_series(id) on delete set null,
  coupon_code      text not null,                                 -- snapshots
  discount_name    text not null,
  student_name     text,
  series_title     text,
  order_paise      integer not null check (order_paise >= 0),
  discount_paise   integer not null check (discount_paise >= 0),
  final_paise      integer not null check (final_paise >= 0),
  status           text not null default 'reserved' check (status in ('reserved', 'redeemed', 'released')),
  reserved_at      timestamptz not null default now(),
  redeemed_at      timestamptz,
  released_at      timestamptz,
  release_reason   text
);
create unique index discount_redemptions_payment_uidx on public.discount_redemptions (payment_id) where payment_id is not null;
create index discount_redemptions_discount_idx on public.discount_redemptions (discount_id, status);
create index discount_redemptions_user_idx on public.discount_redemptions (user_id, discount_id) where user_id is not null;
create index discount_redemptions_series_idx on public.discount_redemptions (series_id) where series_id is not null;
create index discount_redemptions_redeemed_idx on public.discount_redemptions (redeemed_at) where status = 'redeemed';

-- ---------------------------------------------------------------- refunds
create table public.refund_requests (
  id                  uuid primary key default gen_random_uuid(),
  code                text not null unique default ('RFD-' || nextval('public.adm_refund_code_seq')),
  payment_id          uuid references public.payments(id) on delete set null,
  user_id             uuid references public.profiles(id) on delete set null,
  student_name        text not null,                              -- snapshots
  item_title          text not null,
  educator_name       text,
  amount_paise        integer not null check (amount_paise > 0),
  reason_code         text not null default 'other'
                      check (reason_code in ('duplicate_charge', 'technical_issue', 'not_as_described', 'accidental_purchase', 'other')),
  reason_text         text check (char_length(reason_text) <= 1000),
  requested_by        uuid references public.profiles(id) on delete set null,
  requested_by_role   text not null check (requested_by_role in ('student', 'admin', 'system')),
  requested_by_name   text,
  status              text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  decided_by          uuid references public.profiles(id) on delete set null,
  decided_by_name     text,
  decided_at          timestamptz,
  decision_note       text check (char_length(decision_note) <= 1000),
  gateway_status      text not null default 'not_started' check (gateway_status in ('not_started', 'pending', 'processed', 'failed')),
  gateway_refund_id   text,
  gateway_error       text,
  processed_at        timestamptz,
  requested_at        timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  constraint refund_requests_decided check (status in ('pending', 'cancelled') or decided_at is not null)
);
create unique index refund_requests_one_open on public.refund_requests (payment_id) where status = 'pending';
create index refund_requests_status_idx on public.refund_requests (status, requested_at);
create index refund_requests_payment_idx on public.refund_requests (payment_id) where payment_id is not null;
create index refund_requests_user_idx on public.refund_requests (user_id) where user_id is not null;
create index refund_requests_requested_by_idx on public.refund_requests (requested_by) where requested_by is not null;
create index refund_requests_decided_by_idx on public.refund_requests (decided_by) where decided_by is not null;
create index refund_requests_processed_idx on public.refund_requests (processed_at) where gateway_status = 'processed';

-- ---------------------------------------------------------------- payouts
create table public.payouts (
  id                 uuid primary key default gen_random_uuid(),
  code               text not null unique default ('PO-' || nextval('public.adm_payout_code_seq')),
  educator_id        uuid references public.profiles(id) on delete set null,
  educator_name      text not null,                               -- snapshot
  period_start       date,
  period_end         date,
  amount_paise       integer not null check (amount_paise >= 0),
  status             text not null default 'pending' check (status in ('pending', 'processing', 'paid', 'failed', 'cancelled')),
  reference          text,                                        -- bank / UTR reference, entered by hand
  failure_reason     text,
  paid_at            timestamptz,
  created_by         uuid references public.profiles(id) on delete set null,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  constraint payouts_paid_has_date check (status <> 'paid' or paid_at is not null),
  constraint payouts_period check (period_end is null or period_start is null or period_end >= period_start)
);
create index payouts_educator_idx on public.payouts (educator_id) where educator_id is not null;
create index payouts_created_by_idx on public.payouts (created_by) where created_by is not null;
create index payouts_paid_at_idx on public.payouts (paid_at) where status = 'paid';
create index payouts_status_idx on public.payouts (status);

-- -------------------------------------------------------------- triggers
create trigger trg_discounts_touch before update on public.discounts
  for each row execute function public.adm_touch_updated_at();
create trigger trg_payments_touch before update on public.payments
  for each row execute function public.adm_touch_updated_at();
create trigger trg_refund_requests_touch before update on public.refund_requests
  for each row execute function public.adm_touch_updated_at();
create trigger trg_payouts_touch before update on public.payouts
  for each row execute function public.adm_touch_updated_at();

-- ------------------------------------------------------ RLS and privileges
-- No policies on purpose: every read and write goes through SECURITY DEFINER RPCs.
alter table public.discounts            enable row level security;
alter table public.discount_series      enable row level security;
alter table public.discount_events      enable row level security;
alter table public.payments             enable row level security;
alter table public.payment_events       enable row level security;
alter table public.discount_redemptions enable row level security;
alter table public.refund_requests      enable row level security;
alter table public.payouts              enable row level security;

revoke all on table public.discounts, public.discount_series, public.discount_events, public.payments,
  public.payment_events, public.discount_redemptions, public.refund_requests, public.payouts
  from public, anon, authenticated;
revoke all on sequence public.adm_payment_code_seq, public.adm_discount_code_seq, public.adm_refund_code_seq,
  public.adm_payout_code_seq from public, anon, authenticated;

-- -------------------------------------------------------------- settings
-- Existing values are kept (ON CONFLICT DO NOTHING). Change them in the SQL editor:
--   update public.platform_settings set value = '12' where key = 'pay_gst_percent';
insert into public.platform_settings (key, value, description) values
  ('pay_gst_percent', '18'::jsonb, 'Payments: GST percent on test series sales. CONFIRM WITH CLIENT.'),
  ('pay_gst_inclusive', 'true'::jsonb, 'Payments: true = the listed price already includes GST; false = GST is added on top.'),
  ('pay_platform_fee_percent', '0'::jsonb, 'Payments: platform share of an educator''s sale (net of GST), in percent. 0 until confirmed with the client.'),
  ('pay_refund_window_days', '7'::jsonb, 'Payments: days after payment in which a student may request a refund.'),
  ('pay_refund_requires_no_attempts', 'true'::jsonb, 'Payments: true = no refund once the student has started a test of the series.'),
  ('pay_pending_order_ttl_minutes', '30'::jsonb, 'Payments: minutes before an unpaid order expires and its coupon is released.'),
  ('pay_currency', '"INR"'::jsonb, 'Payments: currency code.')
on conflict (key) do nothing;
