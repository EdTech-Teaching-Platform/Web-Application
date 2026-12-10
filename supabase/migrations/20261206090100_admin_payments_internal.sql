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
