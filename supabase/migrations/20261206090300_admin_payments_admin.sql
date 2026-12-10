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
