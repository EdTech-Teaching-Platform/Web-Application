-- Trial for the pending chain, in apply order: 20261130100000 (QA 30 Nov, public_account_notice;
-- edited 2026-12-06 before it was applied) and the payments core 20261206090000 .. 20261206090300.
-- Needs everything up to 20261130090000 applied (the remote state on 2026-12-06). Paste all of it into
-- the SQL editor and run: expect "Success. No rows returned". Everything is rolled back (the last line of
-- this file is "rollback;").
begin;

-- =====================================================================
-- 20261130100000_admin_qa_nov30_fixes.sql
--
-- QA 30 Nov: a student deleted by an admin registers again with the same email
-- and still sees "your account was deleted by the administrator".
-- Cause: public_account_notice only looked at public.profiles. The old profile
-- row keeps the real email (retention), and the new sign-up has no profile row
-- with that email yet (or an unconfirmed email can't sign in yet), so every
-- profile for the email looked deleted.
-- Fix: public_account_notice (ours, 20261130090000) answers "not deleted" when a
-- live Auth user that is not itself a deleted account holds the email. Nothing else changes.
-- No table, lead table, RLS or policy change.
--
-- EDITED 2026-12-06 (before this migration was applied; `migration list --remote`
-- showed it not applied, so it was edited in place): the last return said
-- 'email_free', true unconditionally. The early "live sign-in" check skips Auth
-- users with an approved deletion, so an admin-deleted account whose Auth user was
-- only banned (still holding the address) was reported as free to register
-- again, and sign-up / sign-in / forgot password told the user "You can create a
-- new account with this email" while Auth still refused it (supabase/tests/qa_nov29.sql
-- failed). Rule now: email_free only when no auth.users row holds the address
-- at all (the Auth user was removed or its email scrambled). Only the final
-- return statement (marked 2026-12-06 below) changed.
-- ROLLBACK: scripts/rollback_20261130100000_admin_qa_nov30_fixes.sql
-- =====================================================================
set search_path = public, extensions;

do $pre$
begin
  if to_regprocedure('public.public_account_notice(text)') is null then
    raise exception 'QA 30 Nov preflight: apply 20261130090000 first';
  end if;
end $pre$;

create or replace function public.public_account_notice(p_email text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_total int;
  v_deleted int;
  v_by_admin boolean;
begin
  if v_email = '' or char_length(v_email) > 320 or position('@' in v_email) = 0 then
    return jsonb_build_object('deleted', false);
  end if;
  -- 20261130100000: a live sign-in that is NOT a deleted account holds this email
  -- (the student registered again): not deleted. A deleted account whose Auth
  -- user is only banned still holds the email and keeps the "deleted" answer.
  if exists (select 1 from auth.users u
              where lower(u.email) = v_email and (to_jsonb(u) ->> 'deleted_at') is null
                and not exists (select 1 from public.account_deletion_requests r
                                 where r.user_id = u.id and r.status = 'approved')) then
    return jsonb_build_object('deleted', false);
  end if;
  select count(*),
         count(*) filter (where exists (select 1 from public.account_deletion_requests r
                                         where r.user_id = p.id and r.status = 'approved')),
         bool_or(exists (select 1 from public.account_deletion_requests r
                          where r.user_id = p.id and r.status = 'approved' and not coalesce(r.self_service, false)))
    into v_total, v_deleted, v_by_admin
    from public.profiles p
   where lower(p.email) = v_email and p.role in ('student', 'educator');
  if v_total = 0 or v_deleted < v_total then
    return jsonb_build_object('deleted', false);
  end if;
  -- 2026-12-06: free only when no Auth user holds the address any more (a banned, deleted account still does)
  return jsonb_build_object('deleted', true, 'by_admin', coalesce(v_by_admin, false),
                            'email_free', not exists (select 1 from auth.users u where lower(u.email) = v_email));   -- 2026-12-06
end $$;

revoke all on function public.public_account_notice(text) from public;
grant execute on function public.public_account_notice(text) to anon, authenticated;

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

-- =====================================================================
-- 20261206090100_admin_payments_internal.sql
--
-- Payments core, part 2 of 4: internal functions. Gateway-agnostic: nothing
-- here calls a gateway. A later gateway adapter (an Edge Function with the
-- service-role key) calls these in this order:
--   adm_create_pending_payment -> (create the gateway order) -> adm_attach_gateway_order
--   webhook: adm_record_webhook_event -> adm_complete_payment | adm_fail_payment
--   refunds: approve_refund (admin RPC) -> (gateway refund) -> adm_record_refund_result
--   cron:    adm_expire_stale_payments (scripts/admin_payments_cron.sql)
--
-- Helpers (no grants to any browser role):
--   adm_pay_setting(text) -> jsonb       a pay_* setting, with the built-in default
--   adm_paise_inr(numeric) -> numeric    paise -> rupees (2 decimals)
--   adm_pay_amounts(int, int) -> jsonb   base, discount -> GST and total (paise and INR)
--   adm_pay_coupon_check(...) -> jsonb   coupon rules for one user / series / amount
--   adm_pay_quote(uuid, uuid, text, boolean, uuid) -> jsonb   the full price for a checkout
--   adm_pay_order_json(uuid) -> jsonb    one order, as the student sees it
--   adm_pay_refund_block(uuid, uuid) -> text   why a student may not request a refund (null = may)
--   adm_pay_notify(...)                  best-effort row in the lead's notifications
--   adm_pay_audit(...)                   audit_logs row with the student (or deciding admin) as actor
-- Internal API (SECURITY DEFINER, execute: service_role and postgres only):
--   adm_create_pending_payment(uuid, uuid, text) -> jsonb
--   adm_attach_gateway_order(uuid, text, text) -> jsonb
--   adm_complete_payment(text, text, text, text, integer, text) -> jsonb
--   adm_fail_payment(text, text, text, text) -> jsonb
--   adm_expire_stale_payments() -> int
--   adm_record_webhook_event(text, text, text, jsonb) -> jsonb
--   adm_record_refund_result(uuid, boolean, text, text) -> jsonb
-- Replaced stubs (ours, 20261025120200), now service-role only (they were
-- granted to authenticated; a browser must never mark a payment paid):
--   mark_payment_paid(uuid, text, text, timestamptz, numeric) -> text
--   mark_payment_refunded(uuid, numeric, text) -> void
--
-- Error codes: see docs/PAYMENTS_CORE_CONTRACT.md (UL400 coupon, UL402 payment
-- required, UL412 refund policy (UL403 is taken: account blocked), UL409 state conflict, UL422 amount mismatch,
-- P0002 not found, 22023 bad input, 42501 not allowed).
--
-- Lead objects read: profiles, test_series, quizzes, quiz_attempts, platform_settings,
--   institutions. Written: audit_logs (one row per completed / refunded payment),
--   notifications (best effort, categories 'payment' and 'refund', both in its CHECK).
-- ROLLBACK: scripts/rollback_20261206_admin_payments.sql
-- =====================================================================
set search_path = public, extensions;

do $pre$
declare
  v_problems text[] := '{}';
  v_sig text;
begin
  if to_regclass('public.payments') is null then v_problems := v_problems || 'apply 20261206090000 first'::text; end if;
  foreach v_sig in array array['public.adm_live_series()', 'public.adm_student_is_enrolled(uuid,uuid)',
                               'public.adm_is_account_blocked(uuid)', 'public.adm_series_educators()',
                               'public.mark_payment_paid(uuid,text,text,timestamp with time zone,numeric)',
                               'public.mark_payment_refunded(uuid,numeric,text)'] loop
    if to_regprocedure(v_sig) is null then v_problems := v_problems || ('missing ' || v_sig); end if;
  end loop;
  -- new names must be free
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname in (
                'adm_pay_setting', 'adm_paise_inr', 'adm_pay_amounts', 'adm_pay_coupon_check', 'adm_pay_quote',
                'adm_pay_order_json', 'adm_pay_refund_block', 'adm_pay_notify', 'adm_pay_audit', 'adm_create_pending_payment',
                'adm_attach_gateway_order', 'adm_complete_payment', 'adm_fail_payment', 'adm_expire_stale_payments',
                'adm_record_webhook_event', 'adm_record_refund_result')) then
    v_problems := v_problems || 'a new adm_pay / payment function name is already in use'::text;
  end if;
  if cardinality(v_problems) > 0 then
    raise exception 'payments preflight (internal): %', array_to_string(v_problems, '; ');
  end if;
end $pre$;

-- ================================================================ helpers
create function public.adm_pay_setting(p_key text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(
    (select s.value from public.platform_settings s where s.key = p_key),
    case p_key
      when 'pay_gst_percent' then '18'
      when 'pay_gst_inclusive' then 'true'
      when 'pay_platform_fee_percent' then '0'
      when 'pay_refund_window_days' then '7'
      when 'pay_refund_requires_no_attempts' then 'true'
      when 'pay_pending_order_ttl_minutes' then '30'
      when 'pay_currency' then '"INR"'
    end::jsonb);
$$;

create function public.adm_paise_inr(p_paise numeric) returns numeric
language sql immutable set search_path = public, extensions as $$
  select round(coalesce(p_paise, 0) / 100.0, 2);
$$;

-- GST on the price after discount. Inclusive: the price already contains GST
-- (gst = after - after * 100 / (100 + rate)); exclusive: GST is added on top.
create function public.adm_pay_amounts(p_base_paise integer, p_discount_paise integer) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_rate      numeric := greatest(coalesce((public.adm_pay_setting('pay_gst_percent') #>> '{}')::numeric, 0), 0);
  v_inclusive boolean := coalesce((public.adm_pay_setting('pay_gst_inclusive') #>> '{}')::boolean, true);
  v_base      integer := greatest(coalesce(p_base_paise, 0), 0);
  v_disc      integer := least(greatest(coalesce(p_discount_paise, 0), 0), greatest(coalesce(p_base_paise, 0), 0));
  v_after     integer;
  v_gst       integer;
  v_total     integer;
begin
  v_after := v_base - v_disc;
  if v_inclusive then
    v_gst := v_after - round(v_after * 100 / (100 + v_rate))::integer;
    v_total := v_after;
  else
    v_gst := round(v_after * v_rate / 100)::integer;
    v_total := v_after + v_gst;
  end if;
  return jsonb_build_object(
    'base_paise', v_base, 'discount_paise', v_disc, 'gst_paise', v_gst, 'total_paise', v_total,
    'base_inr', public.adm_paise_inr(v_base), 'discount_inr', public.adm_paise_inr(v_disc),
    'gst_inr', public.adm_paise_inr(v_gst), 'total_inr', public.adm_paise_inr(v_total),
    'gst_percent', v_rate, 'gst_inclusive', v_inclusive,
    'currency', coalesce(public.adm_pay_setting('pay_currency') #>> '{}', 'INR'));
end $$;

-- Coupon rules. Reserved and redeemed uses count against both limits; a
-- payment's own reservation is left out (p_exclude_payment) when re-checking.
-- -> {valid, reason, discount_paise}; reasons: not_found, inactive, not_started,
--    expired, usage_limit_reached, below_min_purchase, not_applicable, already_used
create function public.adm_pay_coupon_check(
  p_discount uuid, p_user uuid, p_series uuid, p_base_paise integer, p_exclude_payment uuid default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  d public.discounts;
  v_used int;
  v_mine int;
  v_off  integer;
begin
  select * into d from public.discounts where id = p_discount;
  if not found then return jsonb_build_object('valid', false, 'reason', 'not_found'); end if;
  if d.status <> 'active' then return jsonb_build_object('valid', false, 'reason', 'inactive'); end if;
  if d.starts_at > now() then return jsonb_build_object('valid', false, 'reason', 'not_started'); end if;
  if d.expires_at is not null and d.expires_at <= now() then return jsonb_build_object('valid', false, 'reason', 'expired'); end if;
  if d.scope = 'selected_series'
     and not exists (select 1 from public.discount_series ds where ds.discount_id = d.id and ds.series_id = p_series) then
    return jsonb_build_object('valid', false, 'reason', 'not_applicable');
  end if;
  if p_base_paise < d.min_purchase_paise then
    return jsonb_build_object('valid', false, 'reason', 'below_min_purchase',
                              'min_purchase_inr', public.adm_paise_inr(d.min_purchase_paise));
  end if;
  select count(*), count(*) filter (where r.user_id = p_user)
    into v_used, v_mine
    from public.discount_redemptions r
   where r.discount_id = d.id and r.status in ('reserved', 'redeemed')
     and (p_exclude_payment is null or r.payment_id is distinct from p_exclude_payment);
  if d.usage_limit is not null and v_used >= d.usage_limit then
    return jsonb_build_object('valid', false, 'reason', 'usage_limit_reached');
  end if;
  if v_mine >= d.per_user_limit then return jsonb_build_object('valid', false, 'reason', 'already_used'); end if;
  v_off := case d.offer_type
             when 'percentage' then least(round(p_base_paise * d.percent_off / 100)::integer,
                                          coalesce(d.max_discount_paise, p_base_paise))
             else d.amount_off_paise end;
  return jsonb_build_object('valid', true, 'reason', null, 'discount_paise', least(greatest(v_off, 0), p_base_paise));
end $$;

-- The full price for (user, series, coupon). Raises for series problems
-- (P0002 not found / not on sale, UL409 free or already owned, 42501 access
-- revoked by an admin); coupon problems come back as coupon.valid = false.
-- p_lock = true locks the coupon row (used when reserving); p_exclude_payment
-- leaves that payment's own reservation out of the limits (reusing an order).
create function public.adm_pay_quote(p_user uuid, p_series uuid, p_code text, p_lock boolean default false,
                                     p_exclude_payment uuid default null)
returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_title   text;
  v_pricing text;
  v_price   numeric;
  v_days    int;
  v_base    integer;
  v_code    text := nullif(upper(btrim(coalesce(p_code, ''))), '');
  v_disc_id uuid;
  v_check   jsonb := null;
  v_off     integer := 0;
begin
  if p_series is null or p_series not in (select public.adm_live_series()) then
    raise exception 'Test series not found.' using errcode = 'P0002';
  end if;
  select s.title, coalesce(sa.pricing, 'free'), coalesce(sa.price_inr, 0), sa.access_days
    into v_title, v_pricing, v_price, v_days
    from public.test_series s left join public.test_series_admin sa on sa.series_id = s.id
   where s.id = p_series;
  if v_pricing <> 'paid' or v_price <= 0 then
    raise exception 'This test series is free. Enrol directly.' using errcode = 'UL409', hint = 'series_free';
  end if;
  if public.adm_student_is_enrolled(p_series, p_user) then
    raise exception 'You already have access to this test series.' using errcode = 'UL409', hint = 'already_owned';
  end if;
  if exists (select 1 from public.admin_series_enrollments e
              where e.series_id = p_series and e.student_id = p_user and e.revoked_at is not null
                and coalesce(e.revoke_reason, '') not like 'refund%') then
    raise exception 'Your access to this series was revoked. Contact support.' using errcode = '42501', hint = 'access_revoked';
  end if;
  v_base := round(v_price * 100)::integer;

  if v_code is not null then
    if p_lock then
      select id into v_disc_id from public.discounts where coupon_code = v_code for update;
    else
      select id into v_disc_id from public.discounts where coupon_code = v_code;
    end if;
    v_check := case when v_disc_id is null then jsonb_build_object('valid', false, 'reason', 'not_found')
                    else public.adm_pay_coupon_check(v_disc_id, p_user, p_series, v_base, p_exclude_payment) end;
    if (v_check ->> 'valid')::boolean then v_off := (v_check ->> 'discount_paise')::integer; end if;
  end if;

  return public.adm_pay_amounts(v_base, v_off) || jsonb_build_object(
    'series_id', p_series, 'series_title', v_title, 'access_days', v_days, 'price_paise', v_base,
    'price_inr', public.adm_paise_inr(v_base),
    'coupon', case when v_code is null then null else jsonb_build_object(
                'code', v_code, 'discount_id', case when (v_check ->> 'valid')::boolean then v_disc_id end,
                'valid', (v_check ->> 'valid')::boolean, 'reason', v_check ->> 'reason',
                'min_purchase_inr', v_check -> 'min_purchase_inr') end);
end $$;

-- Why the caller may not ask for a refund of this payment (null = may ask).
-- Keys: not_paid, window_passed, attempted, already_requested.
create function public.adm_pay_refund_block(p_payment uuid, p_user uuid) returns text
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  p public.payments;
  v_days int := coalesce((public.adm_pay_setting('pay_refund_window_days') #>> '{}')::int, 7);
  v_no_attempts boolean := coalesce((public.adm_pay_setting('pay_refund_requires_no_attempts') #>> '{}')::boolean, true);
begin
  select * into p from public.payments where id = p_payment;
  if not found or p.status <> 'paid' then return 'not_paid'; end if;
  if exists (select 1 from public.refund_requests r where r.payment_id = p.id and r.status = 'pending') then
    return 'already_requested';
  end if;
  if p.paid_at < now() - make_interval(days => v_days) then return 'window_passed'; end if;
  if v_no_attempts and p.series_id is not null and exists (
       select 1 from public.quiz_attempts a join public.quizzes q on q.id = a.quiz_id
        where q.series_id = p.series_id and a.student_id = p_user and a.started_at >= p.paid_at) then
    return 'attempted';
  end if;
  return null;
end $$;

-- One order, as the student sees it (no gateway ids, fees or earnings).
create function public.adm_pay_order_json(p_payment uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
           'id', p.id, 'order_code', p.order_code, 'status', p.status,
           'series_id', p.series_id, 'series_title', p.series_title,
           'base_inr', public.adm_paise_inr(p.base_paise), 'discount_inr', public.adm_paise_inr(p.discount_paise),
           'gst_inr', public.adm_paise_inr(p.gst_paise), 'total_inr', public.adm_paise_inr(p.total_paise),
           'refunded_inr', public.adm_paise_inr(p.refunded_paise),
           'gst_percent', p.gst_percent, 'gst_inclusive', p.gst_inclusive, 'currency', p.currency,
           'coupon_code', p.coupon_code, 'method', p.method, 'access_days', p.access_days,
           'created_at', p.created_at, 'paid_at', p.paid_at, 'expires_at', p.expires_at, 'refunded_at', p.refunded_at,
           'failed_reason', p.failed_reason,
           'refund', (select jsonb_build_object('id', r.id, 'code', r.code, 'status', r.status,
                                                'gateway_status', r.gateway_status,
                                                'amount_inr', public.adm_paise_inr(r.amount_paise),
                                                'requested_at', r.requested_at, 'decided_at', r.decided_at,
                                                'note', r.decision_note)
                        from public.refund_requests r where r.payment_id = p.id
                       order by r.requested_at desc limit 1),
           'refund_block', public.adm_pay_refund_block(p.id, p.user_id))
    from public.payments p where p.id = p_payment;
$$;

-- Best effort: a notification never fails the payment (category must be in
-- the lead's CHECK; 'payment' and 'refund' are).
create function public.adm_pay_notify(p_user uuid, p_category text, p_title text, p_body text,
                                      p_url text, p_payment uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_user is null then return; end if;
  begin
    insert into public.notifications (user_id, category, title, body, action_url, reference_type, reference_id)
    values (p_user, p_category, p_title, p_body, p_url, 'payment', p_payment);
  exception when others then
    raise notice 'payment notification skipped: %', sqlerrm;
  end;
end $$;

-- Audit row with the student as actor (no admin is signed in on the webhook
-- path; audit_logs.actor_id is NOT NULL). Skipped when the profile is gone.
create function public.adm_pay_audit(p_actor uuid, p_action text, p_payment uuid, p_after jsonb, p_reason text default null)
returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v_role text;
begin
  if p_actor is null then return; end if;
  select role into v_role from public.profiles where id = p_actor;
  if v_role is null then return; end if;
  insert into public.audit_logs (actor_id, actor_role, action, target_type, target_id, after_state, reason)
  values (p_actor, v_role, p_action, 'payment', p_payment, p_after, p_reason);
end $$;

-- ============================================================ checkout API
create function public.adm_create_pending_payment(p_user uuid, p_series uuid, p_coupon text default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_profile  record;
  v_quote    jsonb;
  v_coupon   jsonb;
  v_open     public.payments;
  v_pay      public.payments;
  v_ttl      int := greatest(coalesce((public.adm_pay_setting('pay_pending_order_ttl_minutes') #>> '{}')::int, 30), 1);
  v_educator uuid;
  v_ed_name  text;
  v_state    text;
  v_disc     public.discounts;
  v_code     text := nullif(upper(btrim(coalesce(p_coupon, ''))), '');
begin
  if p_user is null or p_series is null then
    raise exception 'User and series are required.' using errcode = '22023';
  end if;
  select p.id, p.role, p.full_name, p.email into v_profile from public.profiles p where p.id = p_user;
  if v_profile.id is null then raise exception 'Account not found.' using errcode = 'P0002'; end if;
  if v_profile.role <> 'student' then
    raise exception 'Only student accounts can buy test series.' using errcode = '42501';
  end if;
  if public.adm_is_account_blocked(p_user)
     or exists (select 1 from public.account_deletion_requests r where r.user_id = p_user and r.status = 'approved') then
    raise exception 'Your account is blocked. Contact support.' using errcode = '42501', hint = 'account_blocked';
  end if;

  -- one checkout at a time per student and series
  perform pg_advisory_xact_lock(hashtextextended('adm_pay:' || p_user::text || ':' || p_series::text, 0));

  -- An open order for the same series: reuse it when nothing changed,
  -- otherwise close it and release its coupon (a late payment on it is still
  -- accepted by adm_complete_payment).
  select * into v_open from public.payments
   where user_id = p_user and series_id = p_series and status in ('created', 'pending') and expires_at > now()
   order by created_at desc limit 1
   for update;

  v_quote := public.adm_pay_quote(p_user, p_series, v_code, true, v_open.id);
  v_coupon := v_quote -> 'coupon';
  if v_coupon is not null and not (v_coupon ->> 'valid')::boolean then
    raise exception 'This coupon can''t be used: %.', replace(v_coupon ->> 'reason', '_', ' ')
      using errcode = 'UL400', hint = v_coupon ->> 'reason';
  end if;

  if v_open.id is not null then
    if v_open.coupon_code is not distinct from v_code
       and v_open.total_paise = (v_quote ->> 'total_paise')::integer
       and v_open.base_paise = (v_quote ->> 'base_paise')::integer then
      return jsonb_build_object('reused', true) || public.adm_pay_order_json(v_open.id) || jsonb_build_object(
        'payment_id', v_open.id, 'amount_paise', v_open.total_paise, 'user_id', v_open.user_id,
        'base_paise', v_open.base_paise, 'discount_paise', v_open.discount_paise, 'gst_paise', v_open.gst_paise,
        'total_paise', v_open.total_paise,
        'student_name', v_open.student_name, 'student_email', v_open.student_email,
        'gateway', v_open.gateway, 'gateway_order_id', v_open.gateway_order_id,
        'receipt', v_open.order_code, 'notes', jsonb_build_object('payment_id', v_open.id, 'order_code', v_open.order_code));
    end if;
    update public.payments set status = 'expired', failed_reason = 'superseded by a new checkout' where id = v_open.id;
    update public.discount_redemptions set status = 'released', released_at = now(), release_reason = 'superseded'
     where payment_id = v_open.id and status = 'reserved';
  end if;

  -- educator snapshot: the educator who created the series, else its only educator
  select sa.created_by, p.full_name into v_educator, v_ed_name
    from public.test_series_admin sa join public.profiles p on p.id = sa.created_by and p.role = 'educator'
   where sa.series_id = p_series;
  if v_educator is null then
    select min(e.educator_id::text)::uuid, min(e.educator_name) into v_educator, v_ed_name
      from public.adm_series_educators() e where e.series_id = p_series
    having count(distinct e.educator_id) = 1;
  end if;
  select coalesce(g.state_code, i.state_code) into v_state
    from public.user_geo g left join public.institutions i on i.id = g.institution_id
   where g.user_id = p_user;

  insert into public.payments (user_id, series_id, student_name, student_email, series_title, price_paise, access_days,
                               state_code, educator_id, educator_name, status, currency,
                               base_paise, discount_paise, gst_paise, total_paise, gst_percent, gst_inclusive,
                               coupon_code, discount_id, expires_at)
  values (p_user, p_series, v_profile.full_name, v_profile.email, v_quote ->> 'series_title',
          (v_quote ->> 'price_paise')::integer, (v_quote ->> 'access_days')::int,
          v_state, v_educator, v_ed_name, 'pending', v_quote ->> 'currency',
          (v_quote ->> 'base_paise')::integer, (v_quote ->> 'discount_paise')::integer,
          (v_quote ->> 'gst_paise')::integer, (v_quote ->> 'total_paise')::integer,
          (v_quote ->> 'gst_percent')::numeric, (v_quote ->> 'gst_inclusive')::boolean,
          v_code, (v_coupon ->> 'discount_id')::uuid, now() + make_interval(mins => v_ttl))
  returning * into v_pay;

  if v_pay.discount_id is not null then
    select * into v_disc from public.discounts where id = v_pay.discount_id;
    insert into public.discount_redemptions (discount_id, payment_id, user_id, series_id, coupon_code, discount_name,
                                             student_name, series_title, order_paise, discount_paise, final_paise)
    values (v_disc.id, v_pay.id, p_user, p_series, v_disc.coupon_code, v_disc.name, v_pay.student_name,
            v_pay.series_title, v_pay.base_paise, v_pay.discount_paise, v_pay.total_paise);
  end if;

  return jsonb_build_object('reused', false) || public.adm_pay_order_json(v_pay.id) || jsonb_build_object(
    'payment_id', v_pay.id, 'amount_paise', v_pay.total_paise, 'user_id', v_pay.user_id,
    'base_paise', v_pay.base_paise, 'discount_paise', v_pay.discount_paise, 'gst_paise', v_pay.gst_paise,
    'total_paise', v_pay.total_paise,
    'student_name', v_pay.student_name, 'student_email', v_pay.student_email,
    'gateway', null, 'gateway_order_id', null,
    'receipt', v_pay.order_code, 'notes', jsonb_build_object('payment_id', v_pay.id, 'order_code', v_pay.order_code));
end $$;

create function public.adm_attach_gateway_order(p_payment_id uuid, p_gateway text, p_order_id text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  p public.payments;
  v_gw text := lower(btrim(coalesce(p_gateway, '')));
  v_order text := btrim(coalesce(p_order_id, ''));
begin
  if v_gw !~ '^[a-z0-9_-]{2,30}$' then raise exception 'Gateway name is not valid.' using errcode = '22023'; end if;
  if v_order = '' or char_length(v_order) > 200 then raise exception 'Gateway order id is not valid.' using errcode = '22023'; end if;
  select * into p from public.payments where id = p_payment_id for update;
  if not found then raise exception 'Payment not found.' using errcode = 'P0002'; end if;
  if p.gateway_order_id is not null then
    if p.gateway = v_gw and p.gateway_order_id = v_order then
      return jsonb_build_object('payment_id', p.id, 'order_code', p.order_code, 'gateway', p.gateway,
                                'gateway_order_id', p.gateway_order_id, 'already_attached', true);
    end if;
    raise exception 'This payment already has a gateway order.' using errcode = 'UL409', hint = 'order_attached';
  end if;
  if p.status not in ('created', 'pending') then
    raise exception 'This payment is %; a gateway order can''t be attached.', p.status using errcode = 'UL409', hint = 'status';
  end if;
  begin
    update public.payments set gateway = v_gw, gateway_order_id = v_order where id = p.id;
  exception when unique_violation then
    raise exception 'This gateway order is already linked to another payment.' using errcode = 'UL409', hint = 'order_in_use';
  end;
  return jsonb_build_object('payment_id', p.id, 'order_code', p.order_code, 'gateway', v_gw,
                            'gateway_order_id', v_order, 'already_attached', false);
end $$;

-- Idempotent. Accepted from created / pending / failed / expired (a gateway can
-- capture after a failed attempt or after our expiry; the money is real).
-- A second call with the same gateway payment id returns the same result.
create function public.adm_complete_payment(
  p_gateway text, p_order_id text, p_gateway_payment_id text, p_method text,
  p_amount_paise integer, p_event_id text default null
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  p        public.payments;
  v_gw     text := lower(btrim(coalesce(p_gateway, '')));
  v_gpid   text := nullif(btrim(coalesce(p_gateway_payment_id, '')), '');
  v_method text := lower(btrim(coalesce(p_method, 'other')));
  v_net    integer;
  v_pct    numeric := least(greatest(coalesce((public.adm_pay_setting('pay_platform_fee_percent') #>> '{}')::numeric, 0), 0), 100);
  v_fee    integer;
  v_earn   integer;
  v_enr    public.admin_series_enrollments;
  v_exp    timestamptz;
  v_result jsonb;
begin
  if v_gpid is null then raise exception 'Gateway payment id is required.' using errcode = '22023'; end if;
  if p_amount_paise is null or p_amount_paise <= 0 then raise exception 'Amount must be positive paise.' using errcode = '22023'; end if;
  if v_method not in ('upi', 'card', 'netbanking', 'wallet', 'other') then v_method := 'other'; end if;

  select * into p from public.payments where gateway = v_gw and gateway_order_id = btrim(coalesce(p_order_id, '')) for update;
  if not found then raise exception 'No payment for this gateway order.' using errcode = 'P0002'; end if;

  if p.status in ('paid', 'partially_refunded', 'refunded') then
    if p.gateway_payment_id = v_gpid then
      v_result := jsonb_build_object('payment_id', p.id, 'order_code', p.order_code, 'status', p.status,
                                     'already_processed', true, 'user_id', p.user_id, 'series_id', p.series_id,
                                     'amount_paise', p.total_paise,
                                     'access_expires_at', (select e.expires_at from public.admin_series_enrollments e
                                                            where e.series_id = p.series_id and e.student_id = p.user_id));
      if p_event_id is not null then
        update public.payment_events set payment_id = p.id, processed_at = coalesce(processed_at, now()),
               result = coalesce(result, v_result)
         where gateway = v_gw and event_id = p_event_id;
      end if;
      return v_result;
    end if;
    raise exception 'This order is already paid with another gateway payment (%). Refund the duplicate.', p.gateway_payment_id
      using errcode = 'UL409', hint = 'duplicate_capture';
  end if;
  if p.status not in ('created', 'pending', 'failed', 'expired') then
    raise exception 'A % payment can''t be completed.', p.status using errcode = 'UL409', hint = 'status';
  end if;
  if p_amount_paise <> p.total_paise then
    raise exception 'Amount mismatch: the gateway reports % paise, the order is % paise.', p_amount_paise, p.total_paise
      using errcode = 'UL422', hint = 'amount_mismatch';
  end if;

  v_net := p.total_paise - p.gst_paise;
  if p.educator_id is null then
    v_fee := v_net; v_earn := 0;
  else
    v_fee := round(v_net * v_pct / 100)::integer; v_earn := v_net - v_fee;
  end if;

  update public.payments
     set status = 'paid', paid_at = now(), gateway_payment_id = v_gpid, method = v_method,
         platform_fee_paise = v_fee, educator_earning_paise = v_earn, failed_reason = null
   where id = p.id
  returning * into p;

  -- the coupon use becomes final (also after a release by expiry: the student paid the discounted price)
  update public.discount_redemptions set status = 'redeemed', redeemed_at = now(), released_at = null, release_reason = null
   where payment_id = p.id;

  -- access: a new or renewed direct enrolment; a refund revocation is cleared
  if p.user_id is not null and p.series_id is not null then
    select * into v_enr from public.admin_series_enrollments
     where series_id = p.series_id and student_id = p.user_id for update;
    v_exp := case when p.access_days is null then null
                  when v_enr.id is not null and v_enr.revoked_at is null and v_enr.expires_at > now()
                    then v_enr.expires_at + make_interval(days => p.access_days)
                  else now() + make_interval(days => p.access_days) end;
    if v_enr.id is null then
      insert into public.admin_series_enrollments (series_id, student_id, enrolled_at, expires_at, amount_paid)
      values (p.series_id, p.user_id, now(), v_exp, public.adm_paise_inr(p.total_paise));
    else
      update public.admin_series_enrollments
         set enrolled_at = case when revoked_at is null and (expires_at is null or expires_at > now()) then enrolled_at else now() end,
             expires_at = v_exp, amount_paid = public.adm_paise_inr(p.total_paise),
             revoked_at = null, revoke_reason = null
       where id = v_enr.id;
    end if;
  end if;

  v_result := jsonb_build_object('payment_id', p.id, 'order_code', p.order_code, 'status', p.status,
                                 'already_processed', false, 'user_id', p.user_id, 'series_id', p.series_id,
                                 'amount_paise', p.total_paise, 'access_expires_at', v_exp);
  perform public.adm_pay_audit(p.user_id, 'payment.completed', p.id,
    jsonb_build_object('order_code', p.order_code, 'series_id', p.series_id, 'total_paise', p.total_paise,
                       'gateway', p.gateway, 'gateway_payment_id', v_gpid, 'coupon_code', p.coupon_code));
  perform public.adm_pay_notify(p.user_id, 'payment', 'Payment received',
    format('Your payment of ₹%s for "%s" was successful. Order %s.', to_char(public.adm_paise_inr(p.total_paise), 'FM999999990.00'),
           p.series_title, p.order_code),
    case when p.series_id is not null then '/student/my-tests/' || p.series_id end, p.id);
  if p_event_id is not null then
    update public.payment_events set payment_id = p.id, processed_at = now(), result = v_result
     where gateway = v_gw and event_id = p_event_id;
  end if;
  return v_result;
end $$;

create function public.adm_fail_payment(p_gateway text, p_order_id text, p_reason text default null, p_event_id text default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  p public.payments;
  v_gw text := lower(btrim(coalesce(p_gateway, '')));
  v_result jsonb;
  v_changed boolean := false;
begin
  select * into p from public.payments where gateway = v_gw and gateway_order_id = btrim(coalesce(p_order_id, '')) for update;
  if not found then raise exception 'No payment for this gateway order.' using errcode = 'P0002'; end if;
  if p.status in ('created', 'pending') then
    update public.payments set status = 'failed', failed_reason = left(coalesce(nullif(btrim(p_reason), ''), 'Payment failed'), 500)
     where id = p.id returning * into p;
    update public.discount_redemptions set status = 'released', released_at = now(), release_reason = 'payment_failed'
     where payment_id = p.id and status = 'reserved';
    v_changed := true;
  end if;
  -- a failure after a success (or after expiry) changes nothing
  v_result := jsonb_build_object('payment_id', p.id, 'order_code', p.order_code, 'status', p.status, 'changed', v_changed);
  if p_event_id is not null then
    update public.payment_events set payment_id = p.id, processed_at = now(), result = v_result
     where gateway = v_gw and event_id = p_event_id;
  end if;
  return v_result;
end $$;

-- Cron (every 5 minutes): unpaid orders past expires_at -> expired, coupon released.
create function public.adm_expire_stale_payments() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare n int;
begin
  with stale as (
    select id from public.payments
     where status in ('created', 'pending') and expires_at <= now()
     for update skip locked
  ), done as (
    update public.payments p set status = 'expired', failed_reason = coalesce(p.failed_reason, 'Order expired before payment')
      from stale where p.id = stale.id
    returning p.id
  ), rel as (
    update public.discount_redemptions r set status = 'released', released_at = now(), release_reason = 'order_expired'
      from done where r.payment_id = done.id and r.status = 'reserved'
    returning r.id
  )
  select count(*) into n from done;
  return n;
end $$;

-- Dedupe webhook deliveries. -> {is_new, id, processed_at, payment_id}
-- is_new = false and processed_at set: already handled, reply 200 and stop.
create function public.adm_record_webhook_event(p_gateway text, p_event_id text, p_type text, p_payload jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_gw text := lower(btrim(coalesce(p_gateway, '')));
  v_ev text := btrim(coalesce(p_event_id, ''));
  v_id uuid;
  e public.payment_events;
begin
  if v_gw = '' or v_ev = '' or char_length(v_ev) > 200 then
    raise exception 'Gateway and event id are required.' using errcode = '22023';
  end if;
  insert into public.payment_events (gateway, event_id, type, payload)
  values (v_gw, v_ev, left(coalesce(nullif(btrim(p_type), ''), 'unknown'), 100), coalesce(p_payload, '{}'::jsonb))
  on conflict (gateway, event_id) do nothing
  returning id into v_id;
  if v_id is not null then
    return jsonb_build_object('is_new', true, 'id', v_id, 'processed_at', null, 'payment_id', null);
  end if;
  select * into e from public.payment_events where gateway = v_gw and event_id = v_ev;
  return jsonb_build_object('is_new', false, 'id', e.id, 'processed_at', e.processed_at, 'payment_id', e.payment_id);
end $$;

-- The gateway's answer to an approved refund. Idempotent: a processed refund
-- is a no-op. A full refund revokes the access it bought, releases the coupon
-- use and zeroes the educator earning and platform fee; a partial one keeps
-- access and scales both down by the refunded share.
create function public.adm_record_refund_result(p_refund_id uuid, p_ok boolean, p_gateway_refund_id text default null,
                                                p_error text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  r public.refund_requests;
  p public.payments;
  v_before integer;
  v_after  integer;
  v_full   boolean;
begin
  select * into r from public.refund_requests where id = p_refund_id for update;
  if not found then raise exception 'Refund request not found.' using errcode = 'P0002'; end if;
  if r.status <> 'approved' then
    raise exception 'Only an approved refund can be recorded (this one is %).', r.status using errcode = 'UL409', hint = 'status';
  end if;
  if r.gateway_status = 'processed' then
    return jsonb_build_object('refund_id', r.id, 'code', r.code, 'gateway_status', r.gateway_status,
                              'already_processed', true, 'payment_id', r.payment_id);
  end if;

  if not coalesce(p_ok, false) then
    update public.refund_requests
       set gateway_status = 'failed', gateway_error = left(coalesce(nullif(btrim(p_error), ''), 'Gateway refund failed'), 1000),
           gateway_refund_id = coalesce(nullif(btrim(p_gateway_refund_id), ''), gateway_refund_id)
     where id = r.id;
    return jsonb_build_object('refund_id', r.id, 'code', r.code, 'gateway_status', 'failed',
                              'already_processed', false, 'payment_id', r.payment_id);
  end if;

  select * into p from public.payments where id = r.payment_id for update;
  if not found then raise exception 'The payment of this refund no longer exists.' using errcode = 'P0002'; end if;
  if p.refunded_paise + r.amount_paise > p.total_paise then
    raise exception 'Refund exceeds the amount paid.' using errcode = 'UL409', hint = 'over_refund';
  end if;
  v_before := p.total_paise - p.refunded_paise;
  v_after := v_before - r.amount_paise;
  v_full := v_after = 0;

  update public.payments
     set refunded_paise = refunded_paise + r.amount_paise, refunded_at = now(),
         status = case when v_full then 'refunded' else 'partially_refunded' end,
         educator_earning_paise = case when v_full then 0 else round(educator_earning_paise::numeric * v_after / v_before)::integer end,
         platform_fee_paise = case when v_full then 0 else round(platform_fee_paise::numeric * v_after / v_before)::integer end
   where id = p.id
  returning * into p;

  if v_full then
    update public.admin_series_enrollments
       set revoked_at = now(), revoke_reason = 'refund ' || r.code
     where series_id = p.series_id and student_id = p.user_id and revoked_at is null;
    update public.discount_redemptions set status = 'released', released_at = now(), release_reason = 'refund ' || r.code
     where payment_id = p.id and status in ('reserved', 'redeemed');
  else
    update public.admin_series_enrollments set amount_paid = public.adm_paise_inr(p.total_paise - p.refunded_paise)
     where series_id = p.series_id and student_id = p.user_id;
  end if;

  update public.refund_requests
     set gateway_status = 'processed', processed_at = now(), gateway_error = null,
         gateway_refund_id = coalesce(nullif(btrim(p_gateway_refund_id), ''), gateway_refund_id)
   where id = r.id;

  perform public.adm_pay_audit(coalesce(r.decided_by, p.user_id), 'payment.refunded', p.id,
    jsonb_build_object('refund_code', r.code, 'amount_paise', r.amount_paise, 'full_refund', v_full,
                       'gateway_refund_id', p_gateway_refund_id));
  perform public.adm_pay_notify(p.user_id, 'refund', 'Refund processed',
    format('₹%s for "%s" (order %s) has been refunded.%s', to_char(public.adm_paise_inr(r.amount_paise), 'FM999999990.00'),
           p.series_title, p.order_code, case when v_full then ' Your access to this series has ended.' else '' end),
    case when p.series_id is not null then '/student/test-series/' || p.series_id end, p.id);

  return jsonb_build_object('refund_id', r.id, 'code', r.code, 'gateway_status', 'processed', 'already_processed', false,
                            'payment_id', p.id, 'payment_status', p.status, 'full_refund', v_full,
                            'refunded_inr', public.adm_paise_inr(p.refunded_paise));
end $$;

-- ===================================================== replaced stubs (ours)
-- mark_payment_paid: STUB from 20261025120200, now a service-role wrapper
-- over adm_complete_payment for the existing payment-webhook placeholder.
-- p_paid_at and p_platform_fee_inr are ignored (paid_at = now(); the fee
-- comes from pay_platform_fee_percent). Returns the order code.
create or replace function public.mark_payment_paid(
  p_payment_id uuid, p_gateway_payment_id text, p_method text default 'other',
  p_paid_at timestamptz default now(), p_platform_fee_inr numeric default 0
) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare p public.payments;
begin
  select * into p from public.payments where id = p_payment_id;
  if not found then raise exception 'Payment not found.' using errcode = 'P0002'; end if;
  if p.gateway_order_id is null then
    raise exception 'Attach the gateway order first (adm_attach_gateway_order).' using errcode = 'UL409', hint = 'no_order';
  end if;
  return public.adm_complete_payment(p.gateway, p.gateway_order_id, p_gateway_payment_id, p_method, p.total_paise, null) ->> 'order_code';
end $$;

-- mark_payment_refunded: STUB from 20261025120200, now a service-role wrapper
-- for refunds started outside the admin flow (e.g. a gateway-side refund
-- webhook): records an approved refund and its processed result.
-- p_amount is in rupees; null = everything not yet refunded.
create or replace function public.mark_payment_refunded(p_payment_id uuid, p_amount numeric default null, p_reason text default null)
returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  p public.payments;
  v_amount integer;
  v_id uuid;
begin
  select * into p from public.payments where id = p_payment_id for update;
  if not found then raise exception 'Payment not found.' using errcode = 'P0002'; end if;
  if p.status not in ('paid', 'partially_refunded') then
    raise exception 'Only a paid payment can be refunded.' using errcode = 'UL409', hint = 'status';
  end if;
  v_amount := coalesce(round(p_amount * 100)::integer, p.total_paise - p.refunded_paise);
  if v_amount <= 0 or v_amount > p.total_paise - p.refunded_paise then
    raise exception 'Refund amount must be between ₹0.01 and ₹%.', public.adm_paise_inr(p.total_paise - p.refunded_paise)
      using errcode = '22023';
  end if;
  insert into public.refund_requests (payment_id, user_id, student_name, item_title, educator_name, amount_paise,
                                      reason_code, reason_text, requested_by_role, requested_by_name, status,
                                      decided_at, decided_by_name, decision_note, gateway_status)
  values (p.id, p.user_id, p.student_name, p.series_title, p.educator_name, v_amount,
          'other', nullif(left(btrim(coalesce(p_reason, '')), 1000), ''), 'system', 'Payment gateway', 'approved',
          now(), 'Payment gateway', 'Refunded at the gateway.', 'pending')
  returning id into v_id;
  perform public.adm_record_refund_result(v_id, true, null, null);
end $$;

-- ================================================================== grants
revoke all on function public.adm_pay_setting(text) from public, anon, authenticated;
revoke all on function public.adm_paise_inr(numeric) from public, anon, authenticated;
revoke all on function public.adm_pay_amounts(integer, integer) from public, anon, authenticated;
revoke all on function public.adm_pay_coupon_check(uuid, uuid, uuid, integer, uuid) from public, anon, authenticated;
revoke all on function public.adm_pay_quote(uuid, uuid, text, boolean, uuid) from public, anon, authenticated;
revoke all on function public.adm_pay_refund_block(uuid, uuid) from public, anon, authenticated;
revoke all on function public.adm_pay_order_json(uuid) from public, anon, authenticated;
revoke all on function public.adm_pay_notify(uuid, text, text, text, text, uuid) from public, anon, authenticated;
revoke all on function public.adm_pay_audit(uuid, text, uuid, jsonb, text) from public, anon, authenticated;

revoke all on function public.adm_create_pending_payment(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.adm_attach_gateway_order(uuid, text, text) from public, anon, authenticated;
revoke all on function public.adm_complete_payment(text, text, text, text, integer, text) from public, anon, authenticated;
revoke all on function public.adm_fail_payment(text, text, text, text) from public, anon, authenticated;
revoke all on function public.adm_expire_stale_payments() from public, anon, authenticated;
revoke all on function public.adm_record_webhook_event(text, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.adm_record_refund_result(uuid, boolean, text, text) from public, anon, authenticated;
revoke all on function public.mark_payment_paid(uuid, text, text, timestamptz, numeric) from public, anon, authenticated;
revoke all on function public.mark_payment_refunded(uuid, numeric, text) from public, anon, authenticated;

grant execute on function public.adm_create_pending_payment(uuid, uuid, text) to service_role;
grant execute on function public.adm_attach_gateway_order(uuid, text, text) to service_role;
grant execute on function public.adm_complete_payment(text, text, text, text, integer, text) to service_role;
grant execute on function public.adm_fail_payment(text, text, text, text) to service_role;
grant execute on function public.adm_expire_stale_payments() to service_role;
grant execute on function public.adm_record_webhook_event(text, text, text, jsonb) to service_role;
grant execute on function public.adm_record_refund_result(uuid, boolean, text, text) to service_role;
grant execute on function public.mark_payment_paid(uuid, text, text, timestamptz, numeric) to service_role;
grant execute on function public.mark_payment_refunded(uuid, numeric, text) to service_role;

-- =====================================================================
-- 20261206090200_admin_payments_student.sql
--
-- Payments core, part 3 of 4: student RPCs. Nothing here calls a gateway and
-- nothing here grants paid access (only adm_complete_payment does).
-- The student is always auth.uid(), never a parameter. Writes and checkout
-- steps use adm_student_writer_uid() (signed in, has a profile, not blocked),
-- as the other student write RPCs do; reads use adm_student_uid().
--
-- New (authenticated only):
--   student_validate_coupon(uuid, text) -> jsonb   final amounts for a coupon (nothing reserved)
--   student_my_orders(int, int) -> jsonb           own orders, newest first, paginated
--   student_get_order(text) -> jsonb               one own order by order code (P0002 otherwise)
--   student_request_refund(uuid, text, text) -> jsonb
-- Replaced (ours, from 20261026100200_student_rpc_series.sql; edits marked
-- -- 20261206090200):
--   student_enroll(uuid)      still refuses a paid series, now with
--                             SQLSTATE UL402 "Please buy this series." (hint payment_required)
--   student_get_series(uuid)  + has_access, + price (adm_pay_amounts; null when free)
--
-- Lead objects read: test_series, quizzes, quiz_attempts, profiles. Written: audit_logs
--   (refund requested).
-- ROLLBACK: scripts/rollback_20261206_admin_payments.sql
-- =====================================================================
set search_path = public, extensions;

do $pre$
declare v_problems text[] := '{}';
begin
  if to_regprocedure('public.adm_pay_quote(uuid,uuid,text,boolean,uuid)') is null then
    v_problems := v_problems || 'apply 20261206090100 first'::text;
  end if;
  if to_regprocedure('public.student_enroll(uuid)') is null or to_regprocedure('public.student_get_series(uuid)') is null
     or to_regprocedure('public.adm_student_writer_uid()') is null then
    v_problems := v_problems || 'missing student RPCs from 20261026100200'::text;
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname in ('student_validate_coupon', 'student_my_orders',
                                                           'student_get_order', 'student_request_refund')) then
    v_problems := v_problems || 'a new student payment RPC name is already in use'::text;
  end if;
  if cardinality(v_problems) > 0 then
    raise exception 'payments preflight (student): %', array_to_string(v_problems, '; ');
  end if;
end $pre$;

-- -> adm_pay_amounts keys + {series_id, series_title, access_days, price_inr,
--    valid, reason, coupon_code}. valid = the coupon applies (false also when no code).
create function public.student_validate_coupon(p_series_id uuid, p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid uuid := public.adm_student_writer_uid();
  v_quote jsonb;
  v_code text := nullif(upper(btrim(coalesce(p_code, ''))), '');
begin
  if v_code is not null and char_length(v_code) > 40 then
    raise exception 'Coupon code is too long.' using errcode = '22023';
  end if;
  v_quote := public.adm_pay_quote(v_uid, p_series_id, v_code, false, null);
  return (v_quote - 'coupon') || jsonb_build_object(
    'coupon_code', v_code,
    'valid', coalesce((v_quote -> 'coupon' ->> 'valid')::boolean, false),
    'reason', case when v_code is null then 'no_code' else v_quote -> 'coupon' ->> 'reason' end,
    'min_purchase_inr', v_quote -> 'coupon' -> 'min_purchase_inr');
end $$;

-- -> {items: [adm_pay_order_json], total, page, size, total_pages}
create function public.student_my_orders(p_page int default 1, p_size int default 10) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_uid  uuid := public.adm_student_uid();
  v_page int := greatest(coalesce(p_page, 1), 1);
  v_size int := least(greatest(coalesce(p_size, 10), 1), 50);
  v_total int;
begin
  select count(*) into v_total from public.payments where user_id = v_uid;
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(public.adm_pay_order_json(x.id) order by x.created_at desc, x.id)
                         from (select id, created_at from public.payments where user_id = v_uid
                                order by created_at desc, id limit v_size offset (v_page - 1) * v_size) x), '[]'::jsonb),
    'total', v_total, 'page', v_page, 'size', v_size,
    'total_pages', greatest(ceil(v_total::numeric / v_size)::int, 1));
end $$;

-- Another student's order (or an unknown code) is "not found": nothing is revealed.
create function public.student_get_order(p_order_code text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_uid uuid := public.adm_student_uid();
  v_id  uuid;
begin
  select id into v_id from public.payments
   where order_code = upper(btrim(coalesce(p_order_code, ''))) and user_id = v_uid;
  if v_id is null then raise exception 'Order not found.' using errcode = 'P0002'; end if;
  return public.adm_pay_order_json(v_id);
end $$;

-- Own paid payment, inside pay_refund_window_days, no test started since
-- payment when pay_refund_requires_no_attempts, one open request per payment.
-- Asks for everything not yet refunded. -> {id, code, status, amount_inr, payment_id, order_code}
create function public.student_request_refund(p_payment_id uuid, p_reason_code text default 'other', p_reason_text text default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid    uuid := public.adm_student_writer_uid();
  p        public.payments;
  v_block  text;
  v_reason text := coalesce(nullif(btrim(p_reason_code), ''), 'other');
  v_text   text := nullif(left(btrim(coalesce(p_reason_text, '')), 1000), '');
  r        public.refund_requests;
begin
  if v_reason not in ('duplicate_charge', 'technical_issue', 'not_as_described', 'accidental_purchase', 'other') then
    raise exception 'Unknown refund reason: %', v_reason using errcode = '22023';
  end if;
  select * into p from public.payments where id = p_payment_id and user_id = v_uid for update;
  if not found then raise exception 'Order not found.' using errcode = 'P0002'; end if;
  v_block := public.adm_pay_refund_block(p.id, v_uid);
  if v_block = 'already_requested' then
    raise exception 'A refund request for this order is already open.' using errcode = 'UL409', hint = v_block;
  elsif v_block = 'not_paid' then
    raise exception 'Only a paid order can be refunded.' using errcode = 'UL409', hint = v_block;
  elsif v_block = 'window_passed' then
    raise exception 'The refund window of % days has passed.', (public.adm_pay_setting('pay_refund_window_days') #>> '{}')
      using errcode = 'UL412', hint = v_block;
  elsif v_block = 'attempted' then
    raise exception 'A refund isn''t possible after you have started a test in this series.' using errcode = 'UL412', hint = v_block;
  end if;

  insert into public.refund_requests (payment_id, user_id, student_name, item_title, educator_name, amount_paise,
                                      reason_code, reason_text, requested_by, requested_by_role, requested_by_name)
  values (p.id, v_uid, p.student_name, p.series_title, p.educator_name, p.total_paise - p.refunded_paise,
          v_reason, v_text, v_uid, 'student', p.student_name)
  returning * into r;
  perform public.adm_pay_audit(v_uid, 'refund.requested', p.id,
    jsonb_build_object('refund_code', r.code, 'amount_paise', r.amount_paise, 'reason_code', v_reason), v_text);
  return jsonb_build_object('id', r.id, 'code', r.code, 'status', r.status, 'amount_inr', public.adm_paise_inr(r.amount_paise),
                            'payment_id', p.id, 'order_code', p.order_code);
end $$;

-- student_get_series: from 20261026100200_student_rpc_series.sql, with the marked 20261206090200 edits.
create or replace function public.student_get_series(p_series_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_uid    uuid := public.adm_student_uid();
  v_access record;
  v_pricing text;    -- 20261206090200
  v_price   numeric; -- 20261206090200
begin
  select a.* into v_access from public.adm_student_series(v_uid) a where a.series_id = p_series_id;
  if p_series_id is null
     or not (p_series_id in (select public.adm_live_series())
             or (v_access.series_id is not null and exists (
                   select 1 from public.test_series s
                     left join public.test_series_admin sa on sa.series_id = s.id
                    where s.id = p_series_id and s.is_active and sa.deleted_at is null))) then
    raise exception 'Test series not found.' using errcode = 'P0002';
  end if;

  -- 20261206090200: price breakdown (null for a free series) and active access
  select coalesce(sa.pricing, 'free'), coalesce(sa.price_inr, 0) into v_pricing, v_price
    from public.test_series s left join public.test_series_admin sa on sa.series_id = s.id where s.id = p_series_id;

  return public.adm_series_card(p_series_id, v_uid) || jsonb_build_object(
    'has_access', v_access.series_id is not null,                                                -- 20261206090200
    'price', case when v_pricing = 'paid' and v_price > 0
                  then public.adm_pay_amounts(round(v_price * 100)::integer, 0) end,          -- 20261206090200
    'instructions', (select instructions from public.test_series where id = p_series_id),
    'enrollment', case when v_access.series_id is null then null else jsonb_build_object(
                    'enrolled_at', v_access.enrolled_at, 'expires_at', v_access.expires_at,
                    'source', v_access.source) end,
    'tests', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', q.id, 'title', q.title, 'description', q.description,
               'position', q.series_sort_order, 'time_limit_mins', q.time_limit_mins,
               'is_proctored', q.is_proctored,
               'questions_count', st.questions, 'total_marks', st.marks,
               'passing_percentage', q.passing_score,
               'opens_at', w.opens_at, 'closes_at', w.closes_at,
               'attempts_used', coalesce(att.used, 0),
               'attempts_allowed', q.max_attempts,
               'attempts_remaining', greatest(q.max_attempts - coalesce(att.used, 0), 0),
               'best_score', att.best_score,
               'best_percentage', att.best_pct,
               'passed', coalesce(att.passed, false),
               'latest_attempt_id', att.latest_id,
               'latest_status', att.latest_status,
               'in_progress_attempt_id', att.in_progress_id)
             order by q.series_sort_order, q.created_at, q.id)
        from public.quizzes q
        left join public.quiz_admin qa on qa.quiz_id = q.id
        cross join lateral public.adm_test_window(q.id) w
        cross join lateral (select count(*) as questions, coalesce(sum(qq.points), 0) as marks
                              from public.quiz_questions qq where qq.quiz_id = q.id) st
        left join lateral (
          select count(*) as used,
                 max(a.score) filter (where a.status in ('submitted', 'timed_out')) as best_score,
                 max(a.percentage) filter (where a.status in ('submitted', 'timed_out')) as best_pct,
                 bool_or(a.passed) as passed,
                 (array_agg(a.id order by a.started_at desc))[1] as latest_id,
                 (array_agg(a.status order by a.started_at desc))[1] as latest_status,
                 (array_agg(a.id order by a.started_at desc) filter (where a.status = 'in_progress'))[1] as in_progress_id
            from public.quiz_attempts a
           where a.quiz_id = q.id and a.student_id = v_uid
        ) att on true
       where q.series_id = p_series_id and coalesce(qa.status, 'published') = 'published'), '[]'::jsonb));
end $$;

-- student_enroll: from 20261026100200_student_rpc_series.sql, with the marked 20261206090200 edit.
create or replace function public.student_enroll(p_series_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid     uuid := public.adm_student_writer_uid();
  v_pricing text;
  v_price   numeric;
  v_days    int;
  v_access  record;
begin
  if p_series_id is null or p_series_id not in (select public.adm_live_series()) then
    raise exception 'Test series not found.' using errcode = 'P0002';
  end if;

  select a.* into v_access from public.adm_student_series(v_uid) a where a.series_id = p_series_id;
  if v_access.series_id is not null then
    return jsonb_build_object('series_id', p_series_id, 'enrolled', true, 'already_enrolled', true,
                              'enrolled_at', v_access.enrolled_at, 'expires_at', v_access.expires_at);
  end if;

  if exists (select 1 from public.admin_series_enrollments
              where series_id = p_series_id and student_id = v_uid and revoked_at is not null) then
    raise exception 'Your access to this series was revoked. Contact support.' using errcode = '42501';
  end if;

  select coalesce(sa.pricing, 'free'), coalesce(sa.price_inr, 0), sa.access_days
    into v_pricing, v_price, v_days
    from public.test_series s left join public.test_series_admin sa on sa.series_id = s.id
   where s.id = p_series_id;

  if v_pricing = 'paid' and v_price > 0 then
    -- 20261206090200: a stable, detectable refusal (was 0A000 'cannot be bought yet');
    -- paid access is granted only by adm_complete_payment
    raise exception 'Please buy this series.' using errcode = 'UL402', hint = 'payment_required';
  end if;

  -- An expired direct enrolment is renewed; a revoked one was refused above.
  insert into public.admin_series_enrollments (series_id, student_id, enrolled_at, expires_at, amount_paid)
  values (p_series_id, v_uid, now(), case when v_days is not null then now() + make_interval(days => v_days) end, 0)
  on conflict (series_id, student_id) do update
     set enrolled_at = excluded.enrolled_at, expires_at = excluded.expires_at
   where admin_series_enrollments.revoked_at is null;

  return jsonb_build_object('series_id', p_series_id, 'enrolled', true, 'already_enrolled', false,
                            'enrolled_at', now(),
                            'expires_at', case when v_days is not null then now() + make_interval(days => v_days) end);
end $$;

-- ================================================================== grants
revoke all on function public.student_validate_coupon(uuid, text) from public, anon;
revoke all on function public.student_my_orders(int, int) from public, anon;
revoke all on function public.student_get_order(text) from public, anon;
revoke all on function public.student_request_refund(uuid, text, text) from public, anon;
grant execute on function public.student_validate_coupon(uuid, text) to authenticated;
grant execute on function public.student_my_orders(int, int) to authenticated;
grant execute on function public.student_get_order(text) to authenticated;
grant execute on function public.student_request_refund(uuid, text, text) to authenticated;
-- unchanged grants restated
revoke all on function public.student_get_series(uuid) from public, anon;
grant execute on function public.student_get_series(uuid) to authenticated;
revoke all on function public.student_enroll(uuid) from public, anon;
grant execute on function public.student_enroll(uuid) to authenticated;

-- =====================================================================
-- 20261206090300_admin_payments_admin.sql
--
-- Payments core, part 4 of 4: the admin RPCs. Every commerce stub of
-- 20261025120200 (and the revenue parts of the dashboard, nav and reports)
-- gets a real implementation with the SAME name, parameters and return keys
-- (checked against discountsApi / transactionsApi / refundsApi /
-- financialApi / regionalApi / reportsApi and the archive). Some rows carry
-- extra keys (order_code, status, gst_inr, ...); no key was removed or renamed.
-- Money is stored in paise and returned in rupees (numeric, 2 decimals) under
-- the existing *_inr keys. Admin check first: adm_require_admin() (=
-- adm_is_platform_admin(), 42501 otherwise). approve_refund calls no gateway.
--
-- Replaced (ours):
--   discounts:     list_discounts, get_discount_stats, get_discount, get_discount_analytics,
--                  create_discount, update_discount, set_discount_status,
--                  list_discount_history, export_discount_redemptions
--   transactions:  list_transactions, get_transaction_stats, get_transaction_filter_options,
--                  get_transaction, export_transactions
--   refunds:       list_pending_refunds, list_refund_history, get_refund_stats, export_refunds,
--                  request_refund, approve_refund, reject_refund
--   financial:     get_financial_summary, get_revenue_trend, get_financial_analytics
--   regional:      get_regional_summary, get_regional_trend, get_revenue_by_region,
--                  list_region_comparison, get_regional_filter_options
--   dashboard:     get_dashboard_revenue (20261025100600), get_admin_nav (20261114090000; refunds badge)
--   reports:       adm_report_enrollment, adm_report_test_series, adm_report_educators,
--                  adm_report_students (20261025120300; revenue columns)
-- New helpers (internal): adm_discount_json(uuid), adm_discount_display_status(uuid),
--   adm_pay_ist_start(date), adm_pay_regional_revenue(date, date)
-- Archive defects fixed (docs/ADMIN_ON_EXISTING_DB.md appendix): no reference to
-- series_enrollments.user_id / created_at (access is admin_series_enrollments
-- student_id / enrolled_at); get_admin_nav keeps status = 'new' callbacks and
-- moderation_reports; payment methods are normalised (an unknown method such as
-- "online" is stored as 'other' instead of failing).
-- Export logging is unchanged: the pages call log_export after a download.
-- Admin writes are audited through adm_audit (discount.*, refund.*).
--
-- ROLLBACK: scripts/rollback_20261206_admin_payments.sql
-- =====================================================================
set search_path = public, extensions;

do $pre$
declare v_problems text[] := '{}';
begin
  if to_regprocedure('public.adm_record_refund_result(uuid,boolean,text,text)') is null then
    v_problems := v_problems || 'apply 20261206090100 first'::text;
  end if;
  if to_regprocedure('public.list_discounts(text,text,text,numeric,numeric,text,integer,integer)') is null
     or to_regprocedure('public.approve_refund(uuid,text)') is null
     or to_regprocedure('public.get_admin_nav()') is null
     or to_regprocedure('public.adm_report_students(date,date,jsonb)') is null
     or to_regprocedure('public.get_dashboard_revenue(integer,text)') is null then
    v_problems := v_problems || 'missing the stub / dashboard / report functions this file replaces'::text;
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname in ('adm_discount_json', 'adm_discount_display_status',
                                                           'adm_pay_ist_start', 'adm_pay_regional_revenue')) then
    v_problems := v_problems || 'a new helper name is already in use'::text;
  end if;
  if cardinality(v_problems) > 0 then
    raise exception 'payments preflight (admin): %', array_to_string(v_problems, '; ');
  end if;
end $pre$;

-- ================================================================ helpers
-- Midnight of an IST calendar date, as timestamptz.
create function public.adm_pay_ist_start(p_day date) returns timestamptz
language sql immutable set search_path = public, extensions as $$
  select p_day::timestamp at time zone 'Asia/Kolkata';
$$;

-- active | scheduled | expired | inactive | archived (expired also covers a used-up limit)
create function public.adm_discount_display_status(p_id uuid) returns text
language sql stable security definer set search_path = public, extensions as $$
  select case
           when d.status = 'archived' then 'archived'
           when d.status = 'inactive' then 'inactive'
           when d.expires_at is not null and d.expires_at <= now() then 'expired'
           when d.usage_limit is not null and (select count(*) from public.discount_redemptions r
                                                where r.discount_id = d.id and r.status in ('reserved', 'redeemed')) >= d.usage_limit
             then 'expired'
           when d.starts_at > now() then 'scheduled'
           else 'active' end
    from public.discounts d where d.id = p_id;
$$;

-- The archived v_discounts_list row, plus per_user_limit, reserved_count and discount_given_inr.
create function public.adm_discount_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
           'id', d.id, 'code', d.code, 'name', d.name, 'description', d.description, 'coupon_code', d.coupon_code,
           'offer_type', d.offer_type,
           'value', case when d.offer_type = 'percentage' then d.percent_off else public.adm_paise_inr(d.amount_off_paise) end,
           'max_discount_inr', case when d.max_discount_paise is not null then public.adm_paise_inr(d.max_discount_paise) end,
           'min_purchase_inr', public.adm_paise_inr(d.min_purchase_paise),
           'usage_limit', d.usage_limit, 'per_user_limit', d.per_user_limit,
           'used_count', u.redeemed, 'reserved_count', u.reserved,
           'left_count', case when d.usage_limit is null then null else greatest(d.usage_limit - u.redeemed - u.reserved, 0) end,
           'discount_given_inr', public.adm_paise_inr(u.given),
           'starts_at', d.starts_at, 'expires_at', d.expires_at, 'scope', d.scope,
           'stored_status', d.status, 'display_status', public.adm_discount_display_status(d.id),
           'value_label', case when d.offer_type = 'percentage' then trim(trailing '.' from trim(trailing '0' from d.percent_off::text)) || '%'
                               else '₹' || trim(trailing '.' from trim(trailing '0' from public.adm_paise_inr(d.amount_off_paise)::text)) end,
           'applies_to', case when d.scope = 'all_test_series' then 'All test series'
                              else (select string_agg(s.title, ', ' order by s.title)
                                      from public.discount_series ds join public.test_series s on s.id = ds.series_id
                                     where ds.discount_id = d.id) end,
           'series_ids', coalesce((select jsonb_agg(ds.series_id) from public.discount_series ds where ds.discount_id = d.id), '[]'::jsonb),
           'created_by', d.created_by, 'created_at', d.created_at, 'updated_at', d.updated_at, 'archived_at', d.archived_at)
    from public.discounts d
    cross join lateral (
      select count(*) filter (where r.status = 'redeemed') as redeemed,
             count(*) filter (where r.status = 'reserved') as reserved,
             coalesce(sum(r.discount_paise) filter (where r.status = 'redeemed'), 0) as given
        from public.discount_redemptions r where r.discount_id = d.id) u
   where d.id = p_id;
$$;

-- Gross revenue per state (payments.state_code snapshot) for an IST date window.
create function public.adm_pay_regional_revenue(p_from date, p_to date)
returns table (state_code text, revenue_paise bigint, txns int)
language sql stable security definer set search_path = public, extensions as $$
  select p.state_code, sum(p.total_paise)::bigint, count(*)::int
    from public.payments p
   where p.status in ('paid', 'partially_refunded', 'refunded') and p.state_code is not null
     and p.paid_at >= public.adm_pay_ist_start(p_from) and p.paid_at < public.adm_pay_ist_start(p_to + 1)
   group by p.state_code;
$$;

-- ============================================================== discounts
create or replace function public.list_discounts(
  p_search text default null, p_status text default null, p_offer_type text default null,
  p_value_min numeric default null, p_value_max numeric default null, p_sort text default 'created_desc',
  p_page int default 1, p_size int default 8
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_like text := public.adm_like(p_search);
  v_size int := least(greatest(coalesce(p_size, 8), 1), 100);
  v_page int := greatest(coalesce(p_page, 1), 1);
begin
  perform public.adm_require_admin();
  return query
  with f as (
    select public.adm_discount_json(d.id) as j, d.created_at
      from public.discounts d
     where (v_like is null or d.name ilike v_like or d.coupon_code ilike v_like or d.code ilike v_like)
       and (p_offer_type is null or p_offer_type in ('', 'all') or d.offer_type = p_offer_type)
  ), g as (
    select f.* from f
     where (p_status is null or p_status in ('', 'all') or f.j ->> 'display_status' = p_status)
       and (p_value_min is null or (f.j ->> 'value')::numeric >= p_value_min)
       and (p_value_max is null or (f.j ->> 'value')::numeric <= p_value_max)
  )
  select g.j, count(*) over ()
    from g
   order by
     case when p_sort = 'name_asc' then g.j ->> 'name' end asc,
     case when p_sort = 'created_asc' then g.created_at end asc,
     case when p_sort = 'expires_asc' then (g.j ->> 'expires_at')::timestamptz end asc nulls last,
     case when p_sort = 'expires_desc' then (g.j ->> 'expires_at')::timestamptz end desc nulls last,
     case when p_sort = 'value_desc' then (g.j ->> 'value')::numeric end desc,
     case when p_sort = 'usage_desc' then (g.j ->> 'used_count')::int end desc,
     g.created_at desc
   limit v_size offset (v_page - 1) * v_size;
end $$;

create or replace function public.get_discount_stats() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return (
    with s as (select public.adm_discount_display_status(d.id) as st from public.discounts d)
    select jsonb_build_object(
      'total', count(*) filter (where st <> 'archived'),
      'active', count(*) filter (where st = 'active'),
      'scheduled', count(*) filter (where st = 'scheduled'),
      'expired', count(*) filter (where st = 'expired'),
      'inactive', count(*) filter (where st = 'inactive'),
      'archived', count(*) filter (where st = 'archived'),
      'total_redemptions', (select count(*) from public.discount_redemptions where status = 'redeemed'),
      'total_discount_given_inr', public.adm_paise_inr((select coalesce(sum(discount_paise), 0)
                                                          from public.discount_redemptions where status = 'redeemed')))
    from s);
end $$;

create or replace function public.get_discount(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return public.adm_discount_json(p_id);
end $$;

create or replace function public.get_discount_analytics(
  p_from date default (current_date - 29), p_to date default current_date
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_from date := coalesce(p_from, current_date - 29);
  v_to   date := coalesce(p_to, current_date);
begin
  perform public.adm_require_admin();
  return (
    with x as (
      select r.* from public.discount_redemptions r
       where r.status = 'redeemed'
         and r.redeemed_at >= public.adm_pay_ist_start(v_from) and r.redeemed_at < public.adm_pay_ist_start(v_to + 1)
    )
    select jsonb_build_object(
      'kpis', (select jsonb_build_object(
                 'redemptions', count(*),
                 'discount_given_inr', public.adm_paise_inr(coalesce(sum(discount_paise), 0)),
                 'revenue_after_discount_inr', public.adm_paise_inr(coalesce(sum(final_paise), 0)),
                 'avg_discount_inr', coalesce(round(avg(discount_paise) / 100.0, 2), 0),
                 'unique_students', count(distinct user_id)) from x),
      'active_discounts', (select count(*) from public.discounts d where public.adm_discount_display_status(d.id) = 'active'),
      'daily', coalesce((select jsonb_agg(jsonb_build_object('day', t.d, 'redemptions', t.c,
                                                             'discount_inr', public.adm_paise_inr(t.s)) order by t.d)
                           from (select (redeemed_at at time zone 'Asia/Kolkata')::date as d, count(*) as c, sum(discount_paise) as s
                                   from x group by 1) t), '[]'::jsonb),
      'top_discounts', coalesce((select jsonb_agg(t) from (
                          select x.discount_id, max(x.discount_name) as name, max(x.coupon_code) as coupon_code,
                                 count(*) as redemptions, public.adm_paise_inr(sum(x.discount_paise)) as discount_inr,
                                 public.adm_paise_inr(sum(x.final_paise)) as revenue_inr
                            from x group by x.discount_id order by count(*) desc, max(x.discount_name) limit 5) t), '[]'::jsonb),
      'by_series', coalesce((select jsonb_agg(t) from (
                      select x.series_id, coalesce(max(s.title), max(x.series_title)) as title, count(*) as redemptions,
                             public.adm_paise_inr(sum(x.discount_paise)) as discount_inr
                        from x left join public.test_series s on s.id = x.series_id
                       group by x.series_id order by count(*) desc limit 10) t), '[]'::jsonb),
      'by_offer_type', coalesce((select jsonb_agg(t) from (
                          select d.offer_type, count(*) as redemptions, public.adm_paise_inr(sum(x.discount_paise)) as discount_inr
                            from x join public.discounts d on d.id = x.discount_id group by d.offer_type) t), '[]'::jsonb)));
end $$;

create or replace function public.create_discount(
  p_name text, p_coupon_code text, p_offer_type text, p_value numeric,
  p_max_discount_inr numeric default null, p_min_purchase_inr numeric default 0,
  p_usage_limit int default null, p_per_user_limit int default 1,
  p_starts_at timestamptz default null, p_expires_at timestamptz default null,
  p_scope text default 'all_test_series', p_series_ids uuid[] default '{}',
  p_description text default null, p_activate boolean default true
) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id     uuid;
  v_code   text := upper(btrim(coalesce(p_coupon_code, '')));
  v_name   text := btrim(coalesce(p_name, ''));
  v_type   text := lower(btrim(coalesce(p_offer_type, '')));
  v_scope  text := coalesce(nullif(btrim(p_scope), ''), 'all_test_series');
  v_status text := case when coalesce(p_activate, true) then 'active' else 'inactive' end;
  v_start  timestamptz := coalesce(p_starts_at, now());
  v_ids    uuid[] := coalesce(p_series_ids, '{}');
begin
  perform public.adm_require_admin();
  if char_length(v_name) not between 2 and 120 then raise exception 'Name must be 2 to 120 characters.' using errcode = '22023'; end if;
  if v_code !~ '^[A-Z0-9_-]{3,20}$' then
    raise exception 'Coupon code must be 3 to 20 letters, digits, - or _.' using errcode = '22023';
  end if;
  if v_type not in ('percentage', 'fixed') then raise exception 'Offer type must be percentage or fixed.' using errcode = '22023'; end if;
  if p_value is null or p_value <= 0 then raise exception 'Value must be more than 0.' using errcode = '22023'; end if;
  if v_type = 'percentage' and p_value > 100 then raise exception 'A percentage can''t be more than 100.' using errcode = '22023'; end if;
  if p_max_discount_inr is not null and v_type <> 'percentage' then
    raise exception 'A maximum discount applies only to percentage offers.' using errcode = '22023';
  end if;
  if p_max_discount_inr is not null and p_max_discount_inr <= 0 then raise exception 'Maximum discount must be more than 0.' using errcode = '22023'; end if;
  if coalesce(p_min_purchase_inr, 0) < 0 then raise exception 'Minimum purchase can''t be negative.' using errcode = '22023'; end if;
  if p_usage_limit is not null and p_usage_limit < 1 then raise exception 'Usage limit must be at least 1.' using errcode = '22023'; end if;
  if coalesce(p_per_user_limit, 1) < 1 then raise exception 'Per-student limit must be at least 1.' using errcode = '22023'; end if;
  if p_expires_at is not null and p_expires_at <= v_start then raise exception 'Expiry must be after the start.' using errcode = '22023'; end if;
  if v_scope not in ('all_test_series', 'selected_series') then raise exception 'Unknown scope: %', v_scope using errcode = '22023'; end if;
  if v_scope = 'selected_series' and cardinality(v_ids) = 0 then raise exception 'Select at least one test series.' using errcode = '22023'; end if;
  if exists (select 1 from public.discounts where coupon_code = v_code) then
    raise exception 'Coupon code % already exists.', v_code using errcode = 'UL409', hint = 'coupon_exists';
  end if;
  if v_scope = 'selected_series' and exists (select 1 from unnest(v_ids) s(id) where not exists (select 1 from public.test_series t where t.id = s.id)) then
    raise exception 'A selected test series no longer exists.' using errcode = 'P0002';
  end if;

  insert into public.discounts (name, description, coupon_code, offer_type, percent_off, amount_off_paise, max_discount_paise,
                                min_purchase_paise, usage_limit, per_user_limit, starts_at, expires_at, scope, status, created_by)
  values (v_name, nullif(btrim(coalesce(p_description, '')), ''), v_code, v_type,
          case when v_type = 'percentage' then round(p_value, 2) end,
          case when v_type = 'fixed' then round(p_value * 100)::integer end,
          case when p_max_discount_inr is not null then round(p_max_discount_inr * 100)::integer end,
          round(coalesce(p_min_purchase_inr, 0) * 100)::integer, p_usage_limit, coalesce(p_per_user_limit, 1),
          v_start, p_expires_at, v_scope, v_status, auth.uid())
  returning id into v_id;
  if v_scope = 'selected_series' then
    insert into public.discount_series (discount_id, series_id) select distinct v_id, s from unnest(v_ids) s;
  end if;
  insert into public.discount_events (discount_id, event_type, to_status, actor_id, actor_name)
  values (v_id, 'created', v_status, auth.uid(), (select full_name from public.profiles where id = auth.uid()));
  perform public.adm_audit('discount.created', 'discount', v_id, null, public.adm_discount_json(v_id));
  return v_id;
end $$;

-- Patch semantics: only keys present change (null clears expires_at / usage_limit / max_discount_inr).
create or replace function public.update_discount(p_id uuid, p_patch jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  o jsonb;
  n jsonb;
  d public.discounts;
  v_type  text;
  v_value numeric;
  v_code  text;
  v_ids   uuid[];
  v_diff  jsonb;
  pp jsonb := coalesce(p_patch, '{}'::jsonb);
begin
  perform public.adm_require_admin();
  select * into d from public.discounts where id = p_id for update;
  if not found then raise exception 'Discount not found.' using errcode = 'P0002'; end if;
  if d.status = 'archived' then raise exception 'Archived discounts can''t be edited. Restore it first.' using errcode = 'UL409', hint = 'archived'; end if;
  o := public.adm_discount_json(p_id);

  v_code := case when pp ? 'coupon_code' then upper(btrim(coalesce(pp ->> 'coupon_code', ''))) else d.coupon_code end;
  if v_code <> d.coupon_code then
    if exists (select 1 from public.discount_redemptions where discount_id = p_id) then
      raise exception 'The coupon code can''t change after it has been used.' using errcode = 'UL409', hint = 'code_used';
    end if;
    if v_code !~ '^[A-Z0-9_-]{3,20}$' then raise exception 'Coupon code must be 3 to 20 letters, digits, - or _.' using errcode = '22023'; end if;
    if exists (select 1 from public.discounts where coupon_code = v_code and id <> p_id) then
      raise exception 'Coupon code % already exists.', v_code using errcode = 'UL409', hint = 'coupon_exists';
    end if;
  end if;
  v_type := case when pp ? 'offer_type' then lower(btrim(coalesce(pp ->> 'offer_type', ''))) else d.offer_type end;
  if v_type not in ('percentage', 'fixed') then raise exception 'Offer type must be percentage or fixed.' using errcode = '22023'; end if;
  v_value := case when pp ? 'value' then (pp ->> 'value')::numeric
                  when d.offer_type = 'percentage' then d.percent_off else d.amount_off_paise / 100.0 end;
  if v_value is null or v_value <= 0 then raise exception 'Value must be more than 0.' using errcode = '22023'; end if;
  if v_type = 'percentage' and v_value > 100 then raise exception 'A percentage can''t be more than 100.' using errcode = '22023'; end if;

  begin
    update public.discounts set
      name = case when pp ? 'name' then btrim(coalesce(pp ->> 'name', '')) else name end,
      description = case when pp ? 'description' then nullif(btrim(coalesce(pp ->> 'description', '')), '') else description end,
      coupon_code = v_code,
      offer_type = v_type,
      percent_off = case when v_type = 'percentage' then round(v_value, 2) end,
      amount_off_paise = case when v_type = 'fixed' then round(v_value * 100)::integer end,
      max_discount_paise = case when v_type <> 'percentage' then null
                                when pp ? 'max_discount_inr' then round((pp ->> 'max_discount_inr')::numeric * 100)::integer
                                else max_discount_paise end,
      min_purchase_paise = case when pp ? 'min_purchase_inr' then round(coalesce((pp ->> 'min_purchase_inr')::numeric, 0) * 100)::integer
                                else min_purchase_paise end,
      usage_limit = case when pp ? 'usage_limit' then (pp ->> 'usage_limit')::int else usage_limit end,
      per_user_limit = case when pp ? 'per_user_limit' then coalesce((pp ->> 'per_user_limit')::int, 1) else per_user_limit end,
      starts_at = case when pp ? 'starts_at' then coalesce((pp ->> 'starts_at')::timestamptz, starts_at) else starts_at end,
      expires_at = case when pp ? 'expires_at' then (pp ->> 'expires_at')::timestamptz else expires_at end,
      scope = case when pp ? 'scope' then coalesce(nullif(btrim(pp ->> 'scope'), ''), 'all_test_series') else scope end
    where id = p_id
    returning * into d;
  exception when check_violation then
    raise exception 'These discount settings aren''t valid (check the name, limits, dates and maximum discount).'
      using errcode = '22023';
  end;

  if pp ? 'series_ids' then
    select coalesce(array_agg(x::uuid), '{}') into v_ids from jsonb_array_elements_text(coalesce(pp -> 'series_ids', '[]'::jsonb)) x;
    delete from public.discount_series where discount_id = p_id;
    if d.scope = 'selected_series' then
      insert into public.discount_series (discount_id, series_id)
      select distinct p_id, s from unnest(v_ids) s where exists (select 1 from public.test_series t where t.id = s);
    end if;
  elsif d.scope = 'all_test_series' then
    delete from public.discount_series where discount_id = p_id;
  end if;
  if d.scope = 'selected_series' and not exists (select 1 from public.discount_series where discount_id = p_id) then
    raise exception 'Select at least one test series.' using errcode = '22023';
  end if;

  n := public.adm_discount_json(p_id);
  select jsonb_object_agg(a.key, jsonb_build_object('from', a.value, 'to', b.value)) into v_diff
    from jsonb_each(o) a join jsonb_each(n) b on a.key = b.key
   where a.value is distinct from b.value and a.key not in ('updated_at', 'display_status', 'left_count', 'value_label', 'applies_to');
  insert into public.discount_events (discount_id, event_type, changes, actor_id, actor_name)
  values (p_id, 'edited', coalesce(v_diff, '{}'::jsonb), auth.uid(), (select full_name from public.profiles where id = auth.uid()));
  perform public.adm_audit('discount.edited', 'discount', p_id, o, n);
end $$;

-- activate | deactivate | archive | restore (restore -> inactive)
create or replace function public.set_discount_status(p_id uuid, p_action text, p_note text default null) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  d public.discounts;
  v_to text;
  v_evt text;
begin
  perform public.adm_require_admin();
  select * into d from public.discounts where id = p_id for update;
  if not found then raise exception 'Discount not found.' using errcode = 'P0002'; end if;
  case lower(coalesce(p_action, ''))
    when 'activate' then
      if d.status = 'archived' then raise exception 'Restore the discount before activating it.' using errcode = 'UL409', hint = 'archived'; end if;
      if d.expires_at is not null and d.expires_at <= now() then
        raise exception 'This discount has expired. Change the expiry date first.' using errcode = 'UL409', hint = 'expired';
      end if;
      v_to := 'active'; v_evt := 'activated';
    when 'deactivate' then
      if d.status = 'archived' then raise exception 'This discount is archived.' using errcode = 'UL409', hint = 'archived'; end if;
      v_to := 'inactive'; v_evt := 'deactivated';
    when 'archive' then v_to := 'archived'; v_evt := 'archived';
    when 'restore' then
      if d.status <> 'archived' then raise exception 'This discount is not archived.' using errcode = 'UL409', hint = 'status'; end if;
      v_to := 'inactive'; v_evt := 'restored';
    else raise exception 'Unknown action: %', p_action using errcode = '22023';
  end case;
  if d.status = v_to then return; end if;
  update public.discounts set status = v_to, archived_at = case when v_to = 'archived' then now() end where id = p_id;
  insert into public.discount_events (discount_id, event_type, from_status, to_status, note, actor_id, actor_name)
  values (p_id, v_evt, d.status, v_to, nullif(btrim(coalesce(p_note, '')), ''), auth.uid(),
          (select full_name from public.profiles where id = auth.uid()));
  perform public.adm_audit('discount.' || v_evt, 'discount', p_id, jsonb_build_object('status', d.status),
                           jsonb_build_object('status', v_to), nullif(btrim(coalesce(p_note, '')), ''));
end $$;

-- Admin actions + redemptions in one timeline. event_type: created, edited,
-- activated, deactivated, archived, restored, redeemed, released (a redeemed use given back by a refund).
create or replace function public.list_discount_history(
  p_search text default null, p_event_type text default null, p_discount_id uuid default null,
  p_from date default null, p_to date default null, p_page int default 1, p_size int default 10
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_like text := public.adm_like(p_search);
  v_size int := least(greatest(coalesce(p_size, 10), 1), 100);
  v_page int := greatest(coalesce(p_page, 1), 1);
begin
  perform public.adm_require_admin();
  return query
  with h as (
    select e.id, e.discount_id, d.code as discount_code, d.name as discount_name, d.coupon_code,
           e.event_type, coalesce(e.actor_name, 'System') as actor_name, null::text as student_name,
           coalesce(e.changes, case when e.from_status is not null or e.to_status is not null
                                    then jsonb_build_object('from', e.from_status, 'to', e.to_status) end) as detail,
           null::numeric as amount, e.note, e.created_at as occurred_at
      from public.discount_events e join public.discounts d on d.id = e.discount_id
    union all
    select r.id, r.discount_id, d.code, r.discount_name, r.coupon_code,
           case when r.status = 'redeemed' then 'redeemed' else 'released' end,
           null::text, r.student_name,
           jsonb_build_object('series_id', r.series_id, 'series_title', r.series_title,
                              'order_amount_inr', public.adm_paise_inr(r.order_paise),
                              'final_amount_inr', public.adm_paise_inr(r.final_paise)),
           public.adm_paise_inr(r.discount_paise), r.release_reason,
           case when r.status = 'redeemed' then r.redeemed_at else r.released_at end
      from public.discount_redemptions r join public.discounts d on d.id = r.discount_id
     where r.status = 'redeemed' or (r.status = 'released' and r.redeemed_at is not null)
  )
  select to_jsonb(h), count(*) over ()
    from h
   where (v_like is null or h.discount_name ilike v_like or h.coupon_code ilike v_like or h.discount_code ilike v_like
          or h.student_name ilike v_like or h.actor_name ilike v_like)
     and (p_event_type is null or p_event_type in ('', 'all') or h.event_type = p_event_type)
     and (p_discount_id is null or h.discount_id = p_discount_id)
     and (p_from is null or h.occurred_at >= public.adm_pay_ist_start(p_from))
     and (p_to is null or h.occurred_at < public.adm_pay_ist_start(p_to + 1))
   order by h.occurred_at desc, h.id
   limit v_size offset (v_page - 1) * v_size;
end $$;

create or replace function public.export_discount_redemptions(p_from date default null, p_to date default null)
returns table (code text, name text, coupon_code text, student text, series text,
               order_amount_inr numeric, discount_amount_inr numeric, final_amount_inr numeric,
               status text, redeemed_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return query
  select d.code, r.discount_name, r.coupon_code, r.student_name, r.series_title,
         public.adm_paise_inr(r.order_paise), public.adm_paise_inr(r.discount_paise), public.adm_paise_inr(r.final_paise),
         r.status, r.redeemed_at
    from public.discount_redemptions r join public.discounts d on d.id = r.discount_id
   where r.redeemed_at is not null
     and (p_from is null or r.redeemed_at >= public.adm_pay_ist_start(p_from))
     and (p_to is null or r.redeemed_at < public.adm_pay_ist_start(p_to + 1))
   order by r.redeemed_at desc;
end $$;

-- =========================================================== transactions
-- The ledger: payments that were paid (paid, partially_refunded, refunded).
-- amount_inr = total charged (incl. GST); txn_code = the order code.
create or replace function public.list_transactions(
  p_search text default null, p_from date default null, p_to date default null,
  p_educator_id uuid default null, p_series_id uuid default null,
  p_min_amount numeric default null, p_max_amount numeric default null, p_method text default null,
  p_sort text default 'newest', p_page int default 1, p_size int default 10
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_like text := public.adm_like(p_search);
  v_size int := least(greatest(coalesce(p_size, 10), 1), 100);
  v_page int := greatest(coalesce(p_page, 1), 1);
begin
  perform public.adm_require_admin();
  return query
  select jsonb_build_object('id', p.id, 'txn_code', p.order_code, 'order_code', p.order_code, 'paid_at', p.paid_at,
                            'student_name', p.student_name, 'series_title', p.series_title, 'educator_name', p.educator_name,
                            'amount_inr', public.adm_paise_inr(p.total_paise), 'status', p.status, 'method', p.method,
                            'refunded_inr', public.adm_paise_inr(p.refunded_paise)),
         count(*) over ()
    from public.payments p
   where p.status in ('paid', 'partially_refunded', 'refunded')
     and (v_like is null or p.order_code ilike v_like or p.student_name ilike v_like or p.student_email ilike v_like
          or p.educator_name ilike v_like or p.series_title ilike v_like or p.gateway_payment_id ilike v_like)
     and (p_from is null or p.paid_at >= public.adm_pay_ist_start(p_from))
     and (p_to is null or p.paid_at < public.adm_pay_ist_start(p_to + 1))
     and (p_educator_id is null or p.educator_id = p_educator_id)
     and (p_series_id is null or p.series_id = p_series_id)
     and (p_min_amount is null or p.total_paise >= round(p_min_amount * 100))
     and (p_max_amount is null or p.total_paise <= round(p_max_amount * 100))
     and (p_method is null or p_method in ('', 'all') or p.method = p_method)
   order by
     case when p_sort = 'oldest' then p.paid_at end asc,
     case when p_sort = 'amount_asc' then p.total_paise end asc,
     case when p_sort = 'amount_desc' then p.total_paise end desc,
     p.paid_at desc, p.id
   limit v_size offset (v_page - 1) * v_size;
end $$;

create or replace function public.get_transaction_stats(
  p_search text default null, p_from date default null, p_to date default null,
  p_educator_id uuid default null, p_series_id uuid default null,
  p_min_amount numeric default null, p_max_amount numeric default null, p_method text default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_like text := public.adm_like(p_search);
begin
  perform public.adm_require_admin();
  return (
    select jsonb_build_object('total_revenue_inr', public.adm_paise_inr(coalesce(sum(p.total_paise), 0)),
                              'total_transactions', count(*),
                              'avg_value_inr', coalesce(round(avg(p.total_paise) / 100.0, 2), 0),
                              'refunded_inr', public.adm_paise_inr(coalesce(sum(p.refunded_paise), 0)))
      from public.payments p
     where p.status in ('paid', 'partially_refunded', 'refunded')
       and (v_like is null or p.order_code ilike v_like or p.student_name ilike v_like or p.student_email ilike v_like
            or p.educator_name ilike v_like or p.series_title ilike v_like or p.gateway_payment_id ilike v_like)
       and (p_from is null or p.paid_at >= public.adm_pay_ist_start(p_from))
       and (p_to is null or p.paid_at < public.adm_pay_ist_start(p_to + 1))
       and (p_educator_id is null or p.educator_id = p_educator_id)
       and (p_series_id is null or p.series_id = p_series_id)
       and (p_min_amount is null or p.total_paise >= round(p_min_amount * 100))
       and (p_max_amount is null or p.total_paise <= round(p_max_amount * 100))
       and (p_method is null or p_method in ('', 'all') or p.method = p_method));
end $$;

create or replace function public.get_transaction_filter_options() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return (
    with v as (select * from public.payments where status in ('paid', 'partially_refunded', 'refunded'))
    select jsonb_build_object(
      'educators', coalesce((select jsonb_agg(jsonb_build_object('id', e.educator_id, 'name', e.educator_name) order by e.educator_name)
                               from (select distinct educator_id, educator_name from v where educator_id is not null) e), '[]'::jsonb),
      'series', coalesce((select jsonb_agg(jsonb_build_object('id', s.series_id, 'title', s.series_title) order by s.series_title)
                            from (select distinct on (series_id) series_id, series_title from v where series_id is not null
                                   order by series_id, paid_at desc) s), '[]'::jsonb),
      'methods', coalesce((select jsonb_agg(distinct method) from v where method is not null), '[]'::jsonb),
      'min_amount_inr', (select public.adm_paise_inr(min(total_paise)) from v having count(*) > 0),
      'max_amount_inr', (select public.adm_paise_inr(max(total_paise)) from v having count(*) > 0),
      'first_date', (select min(paid_at at time zone 'Asia/Kolkata')::date from v),
      'last_date', (select max(paid_at at time zone 'Asia/Kolkata')::date from v)));
end $$;

-- Any status (the detail drawer can open a failed or refunded payment).
create or replace function public.get_transaction(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return (
    select jsonb_build_object(
      'id', p.id, 'txn_code', p.order_code, 'order_code', p.order_code, 'status', p.status,
      'paid_at', p.paid_at, 'created_at', p.created_at, 'expires_at', p.expires_at, 'failed_reason', p.failed_reason,
      'student', jsonb_build_object('id', p.user_id, 'name', p.student_name, 'email', p.student_email),
      'series', jsonb_build_object('id', p.series_id, 'title', p.series_title, 'access_days', p.access_days),
      'educator', jsonb_build_object('id', p.educator_id, 'name', p.educator_name),
      'amounts', jsonb_build_object('list_price_inr', public.adm_paise_inr(p.base_paise),
                                    'discount_inr', public.adm_paise_inr(p.discount_paise),
                                    'gst_inr', public.adm_paise_inr(p.gst_paise), 'gst_percent', p.gst_percent,
                                    'gst_inclusive', p.gst_inclusive,
                                    'paid_inr', public.adm_paise_inr(p.total_paise),
                                    'platform_fee_inr', public.adm_paise_inr(p.platform_fee_paise),
                                    'educator_earning_inr', public.adm_paise_inr(p.educator_earning_paise),
                                    'refunded_inr', public.adm_paise_inr(p.refunded_paise),
                                    'currency', p.currency),
      'coupon', case when p.coupon_code is null then null
                     else jsonb_build_object('code', p.coupon_code, 'discount_id', p.discount_id) end,
      'method', p.method, 'gateway', p.gateway,
      'gateway_order_id', p.gateway_order_id, 'gateway_payment_id', p.gateway_payment_id,
      'refund', case when p.refunded_at is null then null
                     else jsonb_build_object('at', p.refunded_at, 'amount_inr', public.adm_paise_inr(p.refunded_paise)) end,
      'refund_requests', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'code', r.code, 'status', r.status,
                                                                       'gateway_status', r.gateway_status,
                                                                       'amount_inr', public.adm_paise_inr(r.amount_paise),
                                                                       'requested_at', r.requested_at) order by r.requested_at)
                                     from public.refund_requests r where r.payment_id = p.id), '[]'::jsonb),
      'events', coalesce((select jsonb_agg(jsonb_build_object('type', e.type, 'at', e.received_at, 'event_id', e.event_id,
                                                              'processed_at', e.processed_at) order by e.received_at)
                            from public.payment_events e where e.payment_id = p.id), '[]'::jsonb))
      from public.payments p where p.id = p_id);
end $$;

create or replace function public.export_transactions(
  p_search text default null, p_from date default null, p_to date default null,
  p_educator_id uuid default null, p_series_id uuid default null,
  p_min_amount numeric default null, p_max_amount numeric default null,
  p_method text default null, p_sort text default 'newest'
) returns table (transaction_id text, paid_at timestamptz, student text, student_email text,
                 test_series text, educator text, list_price_inr numeric, discount_inr numeric,
                 coupon text, amount_inr numeric, method text, gateway_payment_id text)
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_like text := public.adm_like(p_search);
begin
  perform public.adm_require_admin();
  return query
  select p.order_code, p.paid_at, p.student_name, p.student_email, p.series_title, p.educator_name,
         public.adm_paise_inr(p.base_paise), public.adm_paise_inr(p.discount_paise), p.coupon_code,
         public.adm_paise_inr(p.total_paise), p.method, p.gateway_payment_id
    from public.payments p
   where p.status in ('paid', 'partially_refunded', 'refunded')
     and (v_like is null or p.order_code ilike v_like or p.student_name ilike v_like or p.student_email ilike v_like
          or p.educator_name ilike v_like or p.series_title ilike v_like or p.gateway_payment_id ilike v_like)
     and (p_from is null or p.paid_at >= public.adm_pay_ist_start(p_from))
     and (p_to is null or p.paid_at < public.adm_pay_ist_start(p_to + 1))
     and (p_educator_id is null or p.educator_id = p_educator_id)
     and (p_series_id is null or p.series_id = p_series_id)
     and (p_min_amount is null or p.total_paise >= round(p_min_amount * 100))
     and (p_max_amount is null or p.total_paise <= round(p_max_amount * 100))
     and (p_method is null or p_method in ('', 'all') or p.method = p_method)
   order by
     case when p_sort = 'oldest' then p.paid_at end asc,
     case when p_sort = 'amount_asc' then p.total_paise end asc,
     case when p_sort = 'amount_desc' then p.total_paise end desc,
     p.paid_at desc;
end $$;

-- ================================================================ refunds
create or replace function public.list_pending_refunds(p_page int default 1, p_size int default 20)
returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_size int := least(greatest(coalesce(p_size, 20), 1), 100);
  v_page int := greatest(coalesce(p_page, 1), 1);
begin
  perform public.adm_require_admin();
  return query
  select jsonb_build_object('id', r.id, 'code', r.code, 'student_name', r.student_name, 'item_type', 'test_series',
                            'item_title', r.item_title, 'reason', coalesce(r.reason_text, initcap(replace(r.reason_code, '_', ' '))),
                            'reason_code', r.reason_code, 'educator_name', r.educator_name,
                            'amount_inr', public.adm_paise_inr(r.amount_paise), 'requested_at', r.requested_at,
                            'requested_by_role', r.requested_by_role, 'payment_id', r.payment_id,
                            'txn_code', p.order_code, 'order_code', p.order_code,
                            'paid_inr', public.adm_paise_inr(p.total_paise), 'paid_at', p.paid_at),
         count(*) over ()
    from public.refund_requests r left join public.payments p on p.id = r.payment_id
   where r.status = 'pending'
   order by r.requested_at asc, r.id
   limit v_size offset (v_page - 1) * v_size;
end $$;

create or replace function public.list_refund_history(
  p_status text default null, p_from date default null, p_to date default null,
  p_page int default 1, p_size int default 10
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_size int := least(greatest(coalesce(p_size, 10), 1), 100);
  v_page int := greatest(coalesce(p_page, 1), 1);
begin
  perform public.adm_require_admin();
  return query
  select jsonb_build_object('id', r.id, 'code', r.code, 'item_title', r.item_title, 'item_type', 'test_series',
                            'student_name', r.student_name,
                            'requested_by_role', r.requested_by_role, 'requested_by_name', r.requested_by_name,
                            'amount_inr', public.adm_paise_inr(r.amount_paise), 'requested_at', r.requested_at,
                            'decided_at', r.decided_at, 'decided_by_name', r.decided_by_name, 'status', r.status,
                            'note', r.decision_note, 'gateway_status', r.gateway_status, 'gateway_error', r.gateway_error,
                            'processed_at', r.processed_at, 'txn_code', p.order_code, 'order_code', p.order_code),
         count(*) over ()
    from public.refund_requests r left join public.payments p on p.id = r.payment_id
   where r.status in ('approved', 'rejected')
     and (p_status is null or p_status in ('', 'all') or r.status = p_status)
     and (p_from is null or r.decided_at >= public.adm_pay_ist_start(p_from))
     and (p_to is null or r.decided_at < public.adm_pay_ist_start(p_to + 1))
   order by r.decided_at desc, r.id
   limit v_size offset (v_page - 1) * v_size;
end $$;

create or replace function public.get_refund_stats() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return (
    select jsonb_build_object(
      'pending_count', count(*) filter (where status = 'pending'),
      'pending_amount_inr', public.adm_paise_inr(coalesce(sum(amount_paise) filter (where status = 'pending'), 0)),
      'approved_count', count(*) filter (where status = 'approved'),
      'approved_amount_inr', public.adm_paise_inr(coalesce(sum(amount_paise) filter (where status = 'approved'), 0)),
      'rejected_count', count(*) filter (where status = 'rejected'),
      'gateway_failed', count(*) filter (where status = 'approved' and gateway_status = 'failed'),
      'awaiting_gateway', count(*) filter (where status = 'approved' and gateway_status = 'pending'))
      from public.refund_requests);
end $$;

create or replace function public.export_refunds(p_status text default null, p_from date default null, p_to date default null)
returns table (refund_id text, transaction_id text, student text, item_type text, item text, educator text,
               amount_inr numeric, reason text, requested_by text, requested_at timestamptz,
               status text, decided_by text, decided_at timestamptz, note text, gateway_status text)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return query
  select r.code, p.order_code, r.student_name, 'test_series'::text, r.item_title, r.educator_name,
         public.adm_paise_inr(r.amount_paise), coalesce(r.reason_text, initcap(replace(r.reason_code, '_', ' '))),
         r.requested_by_role, r.requested_at, r.status, r.decided_by_name, r.decided_at, r.decision_note, r.gateway_status
    from public.refund_requests r left join public.payments p on p.id = r.payment_id
   where (p_status is null or p_status in ('', 'all') or r.status = p_status)
     and (p_from is null or r.requested_at >= public.adm_pay_ist_start(p_from))
     and (p_to is null or r.requested_at < public.adm_pay_ist_start(p_to + 1))
   order by r.requested_at desc;
end $$;

-- An admin raises a refund for a student (no refund window for admins).
-- p_amount in rupees; null = everything not yet refunded or already approved.
create or replace function public.request_refund(
  p_payment_id uuid, p_reason_code text default 'other', p_reason_text text default null, p_amount numeric default null
) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare
  p public.payments;
  v_left integer;
  v_amount integer;
  v_reason text := coalesce(nullif(btrim(p_reason_code), ''), 'other');
  v_id uuid;
begin
  perform public.adm_require_admin();
  if v_reason not in ('duplicate_charge', 'technical_issue', 'not_as_described', 'accidental_purchase', 'other') then
    raise exception 'Unknown refund reason: %', v_reason using errcode = '22023';
  end if;
  select * into p from public.payments where id = p_payment_id for update;
  if not found then raise exception 'Payment not found.' using errcode = 'P0002'; end if;
  if p.status not in ('paid', 'partially_refunded') then
    raise exception 'Only a paid payment can be refunded.' using errcode = 'UL409', hint = 'status';
  end if;
  if exists (select 1 from public.refund_requests where payment_id = p.id and status = 'pending') then
    raise exception 'A refund request for this payment is already open.' using errcode = 'UL409', hint = 'already_requested';
  end if;
  v_left := p.total_paise - p.refunded_paise - coalesce((select sum(amount_paise) from public.refund_requests
                                                          where payment_id = p.id and status = 'approved' and gateway_status <> 'processed'), 0);
  v_amount := coalesce(round(p_amount * 100)::integer, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'Refund amount must be between ₹0.01 and ₹%.', public.adm_paise_inr(greatest(v_left, 0)) using errcode = '22023';
  end if;
  insert into public.refund_requests (payment_id, user_id, student_name, item_title, educator_name, amount_paise,
                                      reason_code, reason_text, requested_by, requested_by_role, requested_by_name)
  values (p.id, p.user_id, p.student_name, p.series_title, p.educator_name, v_amount, v_reason,
          nullif(left(btrim(coalesce(p_reason_text, '')), 1000), ''), auth.uid(), 'admin',
          (select full_name from public.profiles where id = auth.uid()))
  returning id into v_id;
  perform public.adm_audit('refund.requested', 'refund', v_id, null,
                           jsonb_build_object('payment_id', p.id, 'amount_paise', v_amount, 'reason_code', v_reason));
  return v_id;
end $$;

-- Approves only. No gateway call: returns what the later process-refund step
-- needs; access and money change when adm_record_refund_result records the
-- gateway's answer.
create or replace function public.approve_refund(p_id uuid, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  r public.refund_requests;
  p public.payments;
  v_left integer;
begin
  perform public.adm_require_admin();
  select * into r from public.refund_requests where id = p_id for update;
  if not found then raise exception 'Refund request not found.' using errcode = 'P0002'; end if;
  if r.status <> 'pending' then raise exception 'This request is already %.', r.status using errcode = 'UL409', hint = 'status'; end if;
  select * into p from public.payments where id = r.payment_id for update;
  if not found then raise exception 'The payment of this refund no longer exists.' using errcode = 'P0002'; end if;
  if p.status not in ('paid', 'partially_refunded') then
    raise exception 'This payment can''t be refunded (it is %).', p.status using errcode = 'UL409', hint = 'payment_status';
  end if;
  v_left := p.total_paise - p.refunded_paise - coalesce((select sum(amount_paise) from public.refund_requests
                                                          where payment_id = p.id and status = 'approved' and gateway_status <> 'processed'), 0);
  if r.amount_paise > v_left then
    raise exception 'The refund is more than what is left to refund (₹%).', public.adm_paise_inr(greatest(v_left, 0))
      using errcode = 'UL409', hint = 'over_refund';
  end if;
  update public.refund_requests
     set status = 'approved', decided_by = auth.uid(), decided_at = now(), gateway_status = 'pending',
         decided_by_name = (select full_name from public.profiles where id = auth.uid()),
         decision_note = nullif(left(btrim(coalesce(p_note, '')), 1000), '')
   where id = r.id;
  perform public.adm_audit('refund.approved', 'refund', r.id, jsonb_build_object('status', 'pending'),
                           jsonb_build_object('status', 'approved', 'amount_paise', r.amount_paise),
                           nullif(btrim(coalesce(p_note, '')), ''));
  return jsonb_build_object(
    'id', r.id, 'code', r.code, 'status', 'approved', 'gateway_status', 'pending', 'next_step', 'process_refund',
    'payment_id', p.id, 'order_code', p.order_code, 'gateway', p.gateway, 'gateway_order_id', p.gateway_order_id,
    'gateway_payment_id', p.gateway_payment_id, 'amount_paise', r.amount_paise, 'amount_inr', public.adm_paise_inr(r.amount_paise),
    'currency', p.currency, 'full_refund', r.amount_paise = p.total_paise - p.refunded_paise,
    'student_name', r.student_name, 'item_title', r.item_title);
end $$;

create or replace function public.reject_refund(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v_note text := btrim(coalesce(p_note, ''));
begin
  perform public.adm_require_admin();
  if char_length(v_note) < 3 then raise exception 'Add a note explaining the rejection.' using errcode = '22023'; end if;
  update public.refund_requests
     set status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = left(v_note, 1000),
         decided_by_name = (select full_name from public.profiles where id = auth.uid())
   where id = p_id and status = 'pending';
  if not found then raise exception 'Request not found or already decided.' using errcode = 'UL409', hint = 'status'; end if;
  perform public.adm_audit('refund.rejected', 'refund', p_id, jsonb_build_object('status', 'pending'),
                           jsonb_build_object('status', 'rejected'), left(v_note, 1000));
  perform public.adm_pay_notify((select user_id from public.refund_requests where id = p_id), 'refund', 'Refund request declined',
                                'Your refund request was declined: ' || left(v_note, 300), null,
                                (select payment_id from public.refund_requests where id = p_id));
end $$;

-- ============================================================== financial
-- gross = charged in range (a later-refunded sale still counts); refunds =
-- processed at the gateway in range; net = gross - refunds - payouts paid.
create or replace function public.get_financial_summary(
  p_range text default 'last_30_days', p_from date default null, p_to date default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_from date; v_to date; t0 timestamptz; t1 timestamptz;
  v_gross bigint; v_txns int; v_fees bigint; v_gst bigint; v_earn bigint;
  v_refunds bigint; v_payouts bigint; v_pending_payouts bigint;
  v_attempts int; v_ok int; v_failed int;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  t0 := public.adm_pay_ist_start(v_from); t1 := public.adm_pay_ist_start(v_to + 1);
  select coalesce(sum(total_paise), 0), count(*), coalesce(sum(platform_fee_paise), 0), coalesce(sum(gst_paise), 0),
         coalesce(sum(educator_earning_paise), 0)
    into v_gross, v_txns, v_fees, v_gst, v_earn
    from public.payments where status in ('paid', 'partially_refunded', 'refunded') and paid_at >= t0 and paid_at < t1;
  select coalesce(sum(amount_paise), 0) into v_refunds
    from public.refund_requests where gateway_status = 'processed' and processed_at >= t0 and processed_at < t1;
  select coalesce(sum(amount_paise), 0) into v_payouts
    from public.payouts where status = 'paid' and paid_at >= t0 and paid_at < t1;
  select coalesce(sum(amount_paise), 0) into v_pending_payouts from public.payouts where status in ('pending', 'processing');
  select count(*) filter (where status in ('paid', 'partially_refunded', 'refunded', 'failed')),
         count(*) filter (where status in ('paid', 'partially_refunded', 'refunded')),
         count(*) filter (where status = 'failed')
    into v_attempts, v_ok, v_failed
    from public.payments where created_at >= t0 and created_at < t1;
  return jsonb_build_object(
    'range', jsonb_build_object('key', p_range, 'from', v_from, 'to', v_to),
    'gross_revenue_inr', public.adm_paise_inr(v_gross), 'transactions', v_txns,
    'refunds_inr', public.adm_paise_inr(v_refunds), 'payouts_paid_inr', public.adm_paise_inr(v_payouts),
    'net_revenue_inr', public.adm_paise_inr(v_gross - v_refunds - v_payouts),
    'platform_fees_inr', public.adm_paise_inr(v_fees), 'pending_payouts_inr', public.adm_paise_inr(v_pending_payouts),
    'gst_inr', public.adm_paise_inr(v_gst), 'educator_earnings_inr', public.adm_paise_inr(v_earn),
    'payment_performance', jsonb_build_object(
      'attempts', v_attempts, 'successful', v_ok, 'failed', v_failed,
      'success_rate_pct', case when v_attempts = 0 then null else round(100.0 * v_ok / v_attempts, 1) end));
end $$;

create or replace function public.get_revenue_trend(
  p_range text default 'last_30_days', p_from date default null, p_to date default null,
  p_granularity text default 'auto'
) returns table (bucket date, revenue_inr numeric, refunds_inr numeric,
                 payouts_inr numeric, net_inr numeric, transactions int)
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date; t0 timestamptz; t1 timestamptz; g text;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  t0 := public.adm_pay_ist_start(v_from); t1 := public.adm_pay_ist_start(v_to + 1);
  g := case when p_granularity in ('day', 'week', 'month') then p_granularity
            when (v_to - v_from) < 92  then 'day'
            when (v_to - v_from) < 400 then 'week'
            else 'month' end;
  return query
  with b as (
    select gs::date as b from generate_series(date_trunc(g, v_from::timestamp), v_to::timestamp, ('1 ' || g)::interval) gs
  ), rev as (
    select date_trunc(g, p.paid_at at time zone 'Asia/Kolkata')::date as b, sum(p.total_paise) as amt, count(*)::int as n
      from public.payments p where p.status in ('paid', 'partially_refunded', 'refunded') and p.paid_at >= t0 and p.paid_at < t1
     group by 1
  ), ref as (
    select date_trunc(g, r.processed_at at time zone 'Asia/Kolkata')::date as b, sum(r.amount_paise) as amt
      from public.refund_requests r where r.gateway_status = 'processed' and r.processed_at >= t0 and r.processed_at < t1
     group by 1
  ), pay as (
    select date_trunc(g, o.paid_at at time zone 'Asia/Kolkata')::date as b, sum(o.amount_paise) as amt
      from public.payouts o where o.status = 'paid' and o.paid_at >= t0 and o.paid_at < t1
     group by 1
  )
  select b.b, public.adm_paise_inr(coalesce(rev.amt, 0)), public.adm_paise_inr(coalesce(ref.amt, 0)),
         public.adm_paise_inr(coalesce(pay.amt, 0)),
         public.adm_paise_inr(coalesce(rev.amt, 0) - coalesce(ref.amt, 0) - coalesce(pay.amt, 0)), coalesce(rev.n, 0)
    from b left join rev on rev.b = b.b left join ref on ref.b = b.b left join pay on pay.b = b.b
   order by b.b;
end $$;

create or replace function public.get_financial_analytics(
  p_range text default 'last_30_days', p_from date default null, p_to date default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return public.get_financial_summary(p_range, p_from, p_to)
         || jsonb_build_object('trend', coalesce((select jsonb_agg(to_jsonb(t) order by t.bucket)
                                                    from public.get_revenue_trend(p_range, p_from, p_to) t), '[]'::jsonb));
end $$;

-- =============================================================== regional
-- Revenue by the student's state at purchase (payments.state_code, from
-- user_geo or the linked institution). Regions listed: those with active
-- institutions or with revenue.
create or replace function public.get_regional_summary(
  p_range text default 'last_30_days', p_from date default null, p_to date default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  return (
    with cur as (select * from public.adm_pay_regional_revenue(v_from, v_to)),
         prv as (select * from public.adm_pay_regional_revenue(v_from - (v_to - v_from) - 1, v_from - 1)),
         g as (select c.state_code, c.revenue_paise,
                      case when p.revenue_paise > 0 then (c.revenue_paise - p.revenue_paise)::numeric / p.revenue_paise * 100 end as growth
                 from cur c left join prv p using (state_code)),
         top as (select g.state_code, g.revenue_paise, rg.name from g join public.regions rg on rg.code = g.state_code
                  order by g.revenue_paise desc, rg.name limit 1)
    select jsonb_build_object(
      'range', jsonb_build_object('key', p_range, 'from', v_from, 'to', v_to),
      'regions_tracked', (select count(*) from (select i.state_code from public.institutions i
                                                 where i.is_active and i.state_code is not null
                                                union select state_code from cur) x),
      'institutions', (select count(*) from public.institutions where is_active),
      'total_revenue_inr', public.adm_paise_inr((select coalesce(sum(revenue_paise), 0) from cur)),
      'top_region', (select jsonb_build_object('code', state_code, 'name', name, 'revenue_inr', public.adm_paise_inr(revenue_paise)) from top),
      'avg_growth_pct', (select round(sum(growth * revenue_paise) / nullif(sum(revenue_paise), 0), 1) from g where growth is not null)));
end $$;

create or replace function public.get_regional_trend(
  p_range text default 'last_30_days', p_from date default null, p_to date default null,
  p_state_code text default null
) returns table (bucket date, revenue_inr numeric, cumulative_inr numeric, transactions int)
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date; t0 timestamptz; t1 timestamptz; g text;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  t0 := public.adm_pay_ist_start(v_from); t1 := public.adm_pay_ist_start(v_to + 1);
  g := case when (v_to - v_from) < 92 then 'day' when (v_to - v_from) < 400 then 'week' else 'month' end;
  return query
  with b as (
    select gs::date as b from generate_series(date_trunc(g, v_from::timestamp), v_to::timestamp, ('1 ' || g)::interval) gs
  ), rev as (
    select date_trunc(g, p.paid_at at time zone 'Asia/Kolkata')::date as b, sum(p.total_paise) as amt, count(*)::int as n
      from public.payments p
     where p.status in ('paid', 'partially_refunded', 'refunded') and p.paid_at >= t0 and p.paid_at < t1
       and (p_state_code is null or p_state_code in ('', 'all') or p.state_code = p_state_code)
     group by 1
  )
  select b.b, public.adm_paise_inr(coalesce(rev.amt, 0)),
         public.adm_paise_inr(sum(coalesce(rev.amt, 0)) over (order by b.b)), coalesce(rev.n, 0)
    from b left join rev on rev.b = b.b
   order by b.b;
end $$;

create or replace function public.get_revenue_by_region(
  p_range text default 'last_30_days', p_from date default null, p_to date default null, p_limit int default 10
) returns table (state_code text, region text, revenue_inr numeric, pct_of_max numeric, pct_of_total numeric)
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  return query
  with c as (select * from public.adm_pay_regional_revenue(v_from, v_to)),
       t as (select coalesce(sum(revenue_paise), 0) as tot, coalesce(max(revenue_paise), 0) as mx from c)
  select r.code, r.name, public.adm_paise_inr(coalesce(c.revenue_paise, 0)),
         case when t.mx = 0 then 0::numeric else round(coalesce(c.revenue_paise, 0)::numeric / t.mx * 100, 1) end,
         case when t.tot = 0 then 0::numeric else round(coalesce(c.revenue_paise, 0)::numeric / t.tot * 100, 1) end
    from public.regions r
    left join c on c.state_code = r.code
   cross join t
   where c.state_code is not null
      or exists (select 1 from public.institutions i where i.state_code = r.code and i.is_active)
   order by coalesce(c.revenue_paise, 0) desc, r.name
   limit least(greatest(coalesce(p_limit, 10), 1), 100);
end $$;

create or replace function public.list_region_comparison(
  p_range text default 'last_30_days', p_from date default null, p_to date default null,
  p_search text default null, p_sort text default 'revenue_desc', p_page int default 1, p_size int default 8
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_from date; v_to date;
  v_like text := public.adm_like(p_search);
  v_size int := least(greatest(coalesce(p_size, 8), 1), 100);
  v_page int := greatest(coalesce(p_page, 1), 1);
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  return query
  with cur as (select * from public.adm_pay_regional_revenue(v_from, v_to)),
       prv as (select * from public.adm_pay_regional_revenue(v_from - (v_to - v_from) - 1, v_from - 1)),
       yoy as (select * from public.adm_pay_regional_revenue((v_from - interval '1 year')::date, (v_to - interval '1 year')::date)),
       base as (
         select r.code, r.name,
                (select count(*) from public.institutions i where i.state_code = r.code and i.is_active) as inst,
                coalesce(cur.revenue_paise, 0) as rev, prv.revenue_paise as prev_rev, yoy.revenue_paise as yoy_rev,
                coalesce(r.primary_city, (select min(i.city) from public.institutions i where i.state_code = r.code and i.is_active)) as city
           from public.regions r
           left join cur on cur.state_code = r.code
           left join prv on prv.state_code = r.code
           left join yoy on yoy.state_code = r.code
          where (cur.state_code is not null or exists (select 1 from public.institutions i where i.state_code = r.code and i.is_active))
            and (v_like is null or r.name ilike v_like or r.primary_city ilike v_like
                 or exists (select 1 from public.institutions i where i.state_code = r.code and i.city ilike v_like))
       ), g as (
         select base.*,
                case when prev_rev > 0 then round((rev - prev_rev)::numeric / prev_rev * 100, 1) end as mom,
                case when yoy_rev > 0 then round((rev - yoy_rev)::numeric / yoy_rev * 100, 1) end as yoy
           from base
       )
  select jsonb_build_object('state_code', g.code, 'region', g.name, 'city', g.city, 'institutions', g.inst,
                            'revenue_inr', public.adm_paise_inr(g.rev), 'mom_pct', g.mom, 'yoy_pct', g.yoy),
         count(*) over ()
    from g
   order by
     case when p_sort = 'name_asc' then g.name end asc,
     case when p_sort = 'mom_desc' then g.mom end desc nulls last,
     case when p_sort = 'yoy_desc' then g.yoy end desc nulls last,
     case when p_sort = 'institutions_desc' then g.inst end desc,
     g.rev desc, g.name
   limit v_size offset (v_page - 1) * v_size;
end $$;

create or replace function public.get_regional_filter_options() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object(
    'regions', jsonb_build_array(jsonb_build_object('code', 'all', 'name', 'All India'))
               || coalesce((select jsonb_agg(jsonb_build_object('code', r.code, 'name', r.name) order by r.name)
                              from public.regions r
                             where exists (select 1 from public.institutions i where i.state_code = r.code and i.is_active)
                                or exists (select 1 from public.payments p where p.state_code = r.code
                                             and p.status in ('paid', 'partially_refunded', 'refunded'))), '[]'::jsonb),
    'ranges', public.adm_range_options());
end $$;

-- ============================================================== dashboard
-- get_dashboard_revenue: STUB from 20261025100600, same keys. Gross charged
-- per bucket (paid_at, IST); previous = the window of the same length before.
create or replace function public.get_dashboard_revenue(p_days int default 60, p_granularity text default 'week')
returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  g      text := case when p_granularity in ('day', 'week', 'month') then p_granularity else 'week' end;
  v_days int  := greatest(coalesce(p_days, 60), 1);
  v_to   date := (now() at time zone 'Asia/Kolkata')::date;
  v_from date := v_to - (greatest(coalesce(p_days, 60), 1) - 1);
  v_total bigint;
  v_prev  bigint;
begin
  perform public.adm_require_admin();
  select coalesce(sum(total_paise), 0) into v_total from public.payments
   where status in ('paid', 'partially_refunded', 'refunded')
     and paid_at >= public.adm_pay_ist_start(v_from) and paid_at < public.adm_pay_ist_start(v_to + 1);
  select coalesce(sum(total_paise), 0) into v_prev from public.payments
   where status in ('paid', 'partially_refunded', 'refunded')
     and paid_at >= public.adm_pay_ist_start(v_from - v_days) and paid_at < public.adm_pay_ist_start(v_from);
  return jsonb_build_object(
    'total_inr', public.adm_paise_inr(v_total), 'previous_inr', public.adm_paise_inr(v_prev),
    'change_pct', case when v_prev > 0 then round((v_total - v_prev)::numeric / v_prev * 100, 1) end,
    'series', coalesce((
      select jsonb_agg(jsonb_build_object('bucket', b.b, 'revenue_inr', public.adm_paise_inr(coalesce(r.amt, 0))) order by b.b)
        from (select gs::date as b from generate_series(date_trunc(g, v_from::timestamp), v_to::timestamp, ('1 ' || g)::interval) gs) b
        left join (select date_trunc(g, p.paid_at at time zone 'Asia/Kolkata')::date as b, sum(p.total_paise) as amt
                     from public.payments p
                    where p.status in ('paid', 'partially_refunded', 'refunded')
                      and p.paid_at >= public.adm_pay_ist_start(v_from) and p.paid_at < public.adm_pay_ist_start(v_to + 1)
                    group by 1) r on r.b = b.b), '[]'::jsonb));
end $$;

-- get_admin_nav: from 20261114090000_admin_qa_nov14.sql, with the marked 20261206090300 edit.
create or replace function public.get_admin_nav() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_series int := 0;
  v_counts jsonb;
begin
  perform public.adm_require_admin();
  if to_regclass('public.test_assignments') is not null then
    -- 20261114090000: open = assigned, in progress, submitted, under review or
    -- revision requested; same rows as the Assign Educators list (a deleted
    -- series' assignments are not counted)
    select count(*)::int into v_series from public.adm_assignment_rows() v
     where v.status in ('assigned', 'in_progress', 'submitted', 'under_review', 'revision_requested');
  end if;
  v_counts := jsonb_build_object(
    'educator_verifications', (select count(*) from public.educator_profiles ep
                                 join public.profiles p on p.id = ep.user_id and p.role = 'educator'
                                 left join public.educator_admin_state st on st.user_id = ep.user_id
                                where ep.verification_status = 'pending'
                                  and coalesce(st.account_status, 'active') <> 'deleted'),
    'series_approvals', v_series,
    'refunds', (select count(*) from public.refund_requests where status = 'pending'),     -- 20261206090300
    'callbacks', (select count(*) from public.callback_requests where status = 'new'),
    'moderation', (select count(*) from public.moderation_reports where status = 'pending'));
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'key', n.key, 'section', n.section, 'label', n.label, 'route', n.route, 'icon', n.icon,
             'badge', nullif((v_counts ->> n.badge_key)::int, 0)) order by n.sort_order)
      from public.admin_nav_items n where n.is_active), '[]'::jsonb);
end $$;

-- ================================================================ reports
-- From 20261025120300_admin_rpc_reports.sql, revenue columns filled (edits marked -- 20261206090300).
create or replace function public.adm_report_enrollment(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with e as (
    select ase.id, ase.series_id, ase.student_id, ase.enrolled_at, ase.revoked_at is null as active,
           ase.amount_paid                                                              -- 20261206090300
      from public.admin_series_enrollments ase
    union all
    select en.id, s.id, en.student_id, en.enrolled_at, en.is_active, 0::numeric           -- 20261206090300
      from public.test_series s
      join public.enrollments en on en.course_id = s.course_id
     where s.course_id is distinct from public.adm_house_course_id()
  ), ed as (
    select se.series_id, string_agg(distinct se.educator_name, ', ') as names, array_agg(se.educator_id) as ids
      from public.adm_series_educators() se group by se.series_id
  )
  select jsonb_build_object(
           'enrollment_id', e.id, 'student', p.full_name, 'email', p.email, 'test_series', r.title,
           'educator', ed.names,
           'enrolled_on', (e.enrolled_at at time zone 'Asia/Kolkata')::date,
           'status', case when e.active then 'active' else 'revoked' end,
           'amount_paid_inr', coalesce(e.amount_paid, 0))                                 -- 20261206090300
    from e
    join public.profiles p on p.id = e.student_id
    join public.adm_series_rows() r on r.id = e.series_id
    left join ed on ed.series_id = e.series_id
   where e.enrolled_at >= p_from::timestamp at time zone 'Asia/Kolkata'
     and e.enrolled_at <  (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
     and (p_f ->> 'series_id' is null or e.series_id = (p_f ->> 'series_id')::uuid)
     and (p_f ->> 'educator_id' is null or (p_f ->> 'educator_id')::uuid = any (coalesce(ed.ids, '{}')))
     and (p_f ->> 'status' is null or (case when e.active then 'active' else 'revoked' end) = p_f ->> 'status')
   order by e.enrolled_at desc;
$$;

create or replace function public.adm_report_test_series(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with ed as (
    select se.series_id, string_agg(distinct se.educator_name, ', ') as names, array_agg(se.educator_id) as ids
      from public.adm_series_educators() se group by se.series_id
  ), enr as (
    select st.series_id, count(distinct st.student_id) as n from public.adm_series_students() st group by st.series_id
  ), rev as (                                                                              -- 20261206090300: net of refunds
    select p.series_id, sum(p.total_paise - p.refunded_paise) as paise from public.payments p
     where p.status in ('paid', 'partially_refunded', 'refunded') and p.series_id is not null group by p.series_id
  )
  select jsonb_build_object(
           'title', r.title, 'subject', r.subject_name, 'status', r.status, 'pricing', r.pricing,
           'price_inr', r.price_inr, 'educators', ed.names,
           'created_on', (r.created_at at time zone 'Asia/Kolkata')::date,
           'enrollments', coalesce(enr.n, 0), 'revenue_inr', public.adm_paise_inr(coalesce(rev.paise, 0)))   -- 20261206090300
    from public.adm_series_rows() r
    left join ed on ed.series_id = r.id
    left join enr on enr.series_id = r.id
    left join rev on rev.series_id = r.id                                                  -- 20261206090300
   where r.created_at >= p_from::timestamp at time zone 'Asia/Kolkata'
     and r.created_at <  (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
     and (p_f ->> 'subject_id' is null or r.subject_category_id = (p_f ->> 'subject_id')::uuid)
     and (p_f ->> 'status' is null or r.status = p_f ->> 'status')
     and (p_f ->> 'pricing' is null or r.pricing = p_f ->> 'pricing')
     and (p_f ->> 'educator_id' is null or (p_f ->> 'educator_id')::uuid = any (coalesce(ed.ids, '{}')))
   order by r.created_at desc;
$$;

create or replace function public.adm_report_educators(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with b as (
    select x.*, case when x.verification_status in ('under_review', 'changes_requested') then 'pending'
                     else x.verification_status end as verification
      from public.adm_educator_base() x
  )
  select jsonb_build_object(
           'educator', b.full_name, 'email', b.email, 'verification_status', b.verification,
           'account_status', b.account_status, 'joined_on', (b.joined_at at time zone 'Asia/Kolkata')::date,
           'series_assigned', (select count(distinct a.series_id) from public.test_assignments a
                                where a.educator_id = b.id and a.status not in ('cancelled', 'rejected')),
           'sales', coalesce(pay.n, 0), 'earnings_inr', public.adm_paise_inr(coalesce(pay.earn, 0)))   -- 20261206090300
    from b
    left join lateral (select count(*) as n, sum(p.educator_earning_paise) as earn             -- 20261206090300
                         from public.payments p
                        where p.educator_id = b.id and p.status in ('paid', 'partially_refunded', 'refunded')) pay on true
   where b.joined_at >= p_from::timestamp at time zone 'Asia/Kolkata'
     and b.joined_at <  (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
     and (p_f ->> 'verification_status' is null or b.verification = p_f ->> 'verification_status')
     and (p_f ->> 'account_status' is null or b.account_status = p_f ->> 'account_status')
   order by b.joined_at desc;
$$;

create or replace function public.adm_report_students(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with s as (
    select p.id, p.full_name, p.email, sp.grade, coalesce(st.account_status, 'active') as acct, p.created_at,
           (select count(*) from public.enrollments en where en.student_id = p.id)
           + (select count(*) from public.admin_series_enrollments ase where ase.student_id = p.id) as enr,
           (select coalesce(sum(pm.total_paise - pm.refunded_paise), 0) from public.payments pm      -- 20261206090300
             where pm.user_id = p.id and pm.status in ('paid', 'partially_refunded', 'refunded')) as spent
      from public.profiles p
      left join public.student_profiles sp on sp.user_id = p.id
      left join public.students st on st.id = p.id
     where p.role = 'student'
       and p.created_at >= p_from::timestamp at time zone 'Asia/Kolkata'
       and p.created_at <  (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
       and (p_f ->> 'grade' is null or sp.grade = p_f ->> 'grade')
       and (p_f ->> 'account_status' is null or coalesce(st.account_status, 'active') = p_f ->> 'account_status')
  )
  select jsonb_build_object('student', s.full_name, 'email', s.email, 'grade', s.grade, 'account_status', s.acct,
                            'registered_on', (s.created_at at time zone 'Asia/Kolkata')::date,
                            'enrollments', s.enr, 'total_spent_inr', public.adm_paise_inr(s.spent))   -- 20261206090300
    from s
   where p_f ->> 'has_enrollment' is null
      or (p_f ->> 'has_enrollment' = 'yes' and s.enr > 0)
      or (p_f ->> 'has_enrollment' = 'no' and s.enr = 0)
   order by s.created_at desc;
$$;

-- ================================================================== grants
revoke all on function public.adm_pay_ist_start(date) from public, anon, authenticated;
revoke all on function public.adm_discount_display_status(uuid) from public, anon, authenticated;
revoke all on function public.adm_discount_json(uuid) from public, anon, authenticated;
revoke all on function public.adm_pay_regional_revenue(date, date) from public, anon, authenticated;
-- Replaced functions keep their grants (create or replace); restated for the
-- record. Browser RPCs: authenticated only (each checks for an admin first).
revoke all on function public.list_discounts(text, text, text, numeric, numeric, text, int, int) from public, anon;
revoke all on function public.get_discount_stats() from public, anon;
revoke all on function public.get_discount(uuid) from public, anon;
revoke all on function public.get_discount_analytics(date, date) from public, anon;
revoke all on function public.create_discount(text, text, text, numeric, numeric, numeric, int, int, timestamptz, timestamptz, text, uuid[], text, boolean) from public, anon;
revoke all on function public.update_discount(uuid, jsonb) from public, anon;
revoke all on function public.set_discount_status(uuid, text, text) from public, anon;
revoke all on function public.list_discount_history(text, text, uuid, date, date, int, int) from public, anon;
revoke all on function public.export_discount_redemptions(date, date) from public, anon;
revoke all on function public.list_transactions(text, date, date, uuid, uuid, numeric, numeric, text, text, int, int) from public, anon;
revoke all on function public.get_transaction_stats(text, date, date, uuid, uuid, numeric, numeric, text) from public, anon;
revoke all on function public.get_transaction_filter_options() from public, anon;
revoke all on function public.get_transaction(uuid) from public, anon;
revoke all on function public.export_transactions(text, date, date, uuid, uuid, numeric, numeric, text, text) from public, anon;
revoke all on function public.list_pending_refunds(int, int) from public, anon;
revoke all on function public.list_refund_history(text, date, date, int, int) from public, anon;
revoke all on function public.get_refund_stats() from public, anon;
revoke all on function public.export_refunds(text, date, date) from public, anon;
revoke all on function public.request_refund(uuid, text, text, numeric) from public, anon;
revoke all on function public.approve_refund(uuid, text) from public, anon;
revoke all on function public.reject_refund(uuid, text) from public, anon;
revoke all on function public.get_financial_summary(text, date, date) from public, anon;
revoke all on function public.get_revenue_trend(text, date, date, text) from public, anon;
revoke all on function public.get_financial_analytics(text, date, date) from public, anon;
revoke all on function public.get_regional_summary(text, date, date) from public, anon;
revoke all on function public.get_regional_trend(text, date, date, text) from public, anon;
revoke all on function public.get_revenue_by_region(text, date, date, int) from public, anon;
revoke all on function public.list_region_comparison(text, date, date, text, text, int, int) from public, anon;
revoke all on function public.get_regional_filter_options() from public, anon;
revoke all on function public.get_dashboard_revenue(int, text) from public, anon;
revoke all on function public.get_admin_nav() from public, anon;

grant execute on function public.list_discounts(text, text, text, numeric, numeric, text, int, int) to authenticated;
grant execute on function public.get_discount_stats() to authenticated;
grant execute on function public.get_discount(uuid) to authenticated;
grant execute on function public.get_discount_analytics(date, date) to authenticated;
grant execute on function public.create_discount(text, text, text, numeric, numeric, numeric, int, int, timestamptz, timestamptz, text, uuid[], text, boolean) to authenticated;
grant execute on function public.update_discount(uuid, jsonb) to authenticated;
grant execute on function public.set_discount_status(uuid, text, text) to authenticated;
grant execute on function public.list_discount_history(text, text, uuid, date, date, int, int) to authenticated;
grant execute on function public.export_discount_redemptions(date, date) to authenticated;
grant execute on function public.list_transactions(text, date, date, uuid, uuid, numeric, numeric, text, text, int, int) to authenticated;
grant execute on function public.get_transaction_stats(text, date, date, uuid, uuid, numeric, numeric, text) to authenticated;
grant execute on function public.get_transaction_filter_options() to authenticated;
grant execute on function public.get_transaction(uuid) to authenticated;
grant execute on function public.export_transactions(text, date, date, uuid, uuid, numeric, numeric, text, text) to authenticated;
grant execute on function public.list_pending_refunds(int, int) to authenticated;
grant execute on function public.list_refund_history(text, date, date, int, int) to authenticated;
grant execute on function public.get_refund_stats() to authenticated;
grant execute on function public.export_refunds(text, date, date) to authenticated;
grant execute on function public.request_refund(uuid, text, text, numeric) to authenticated;
grant execute on function public.approve_refund(uuid, text) to authenticated;
grant execute on function public.reject_refund(uuid, text) to authenticated;
grant execute on function public.get_financial_summary(text, date, date) to authenticated;
grant execute on function public.get_revenue_trend(text, date, date, text) to authenticated;
grant execute on function public.get_financial_analytics(text, date, date) to authenticated;
grant execute on function public.get_regional_summary(text, date, date) to authenticated;
grant execute on function public.get_regional_trend(text, date, date, text) to authenticated;
grant execute on function public.get_revenue_by_region(text, date, date, int) to authenticated;
grant execute on function public.list_region_comparison(text, date, date, text, text, int, int) to authenticated;
grant execute on function public.get_regional_filter_options() to authenticated;
grant execute on function public.get_dashboard_revenue(int, text) to authenticated;
grant execute on function public.get_admin_nav() to authenticated;

rollback;
