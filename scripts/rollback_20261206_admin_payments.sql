-- =====================================================================
-- scripts/rollback_20261206_admin_payments.sql
--
-- Rolls back the payments core: 20261206090300, 20261206090200, 20261206090100
-- and 20261206090000, in that order. GENERATED: every restored function is
-- copied verbatim from the migration named above it.
--
-- WARNING: this DROPS the payments tables. Use it only before real payments
-- exist, or after exporting them (payments, payment_events, discounts,
-- discount_redemptions, refund_requests, payouts). Paid students keep their
-- admin_series_enrollments rows (those are not touched here).
--
-- Run it in the SQL editor (it is one transaction), then remove the four
-- versions from the migration history so a later push re-applies them:
--   supabase migration repair --status reverted 20261206090300 20261206090200 20261206090100 20261206090000 --remote
-- (needs "approved: supabase migration repair ...").
-- Unschedule the cron job first if scripts/admin_payments_cron.sql was run:
--   select cron.unschedule(j.jobid) from cron.job j where j.jobname = 'adm_expire_stale_payments';
-- =====================================================================
begin;
set local search_path = public, extensions;


-- ----------------------------------------------- 20261206090300 (admin RPCs)

-- list_discounts: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.list_discounts(
  p_search text default null, p_status text default null, p_offer_type text default null,
  p_value_min numeric default null, p_value_max numeric default null, p_sort text default 'created_desc',
  p_page int default 1, p_size int default 8
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- get_discount_stats: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_discount_stats() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object('total', 0, 'active', 0, 'scheduled', 0, 'expired', 0, 'inactive', 0, 'archived', 0,
                            'total_redemptions', 0, 'total_discount_given_inr', 0);
end $$;

-- get_discount: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_discount(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return null;
end $$;

-- get_discount_analytics: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_discount_analytics(
  p_from date default (current_date - 29), p_to date default current_date
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object(
    'kpis', jsonb_build_object('redemptions', 0, 'discount_given_inr', 0, 'revenue_after_discount_inr', 0,
                               'avg_discount_inr', 0, 'unique_students', 0),
    'active_discounts', 0,
    'daily', '[]'::jsonb, 'top_discounts', '[]'::jsonb, 'by_series', '[]'::jsonb, 'by_offer_type', '[]'::jsonb);
end $$;

-- create_discount: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.create_discount(
  p_name text, p_coupon_code text, p_offer_type text, p_value numeric,
  p_max_discount_inr numeric default null, p_min_purchase_inr numeric default 0,
  p_usage_limit int default null, p_per_user_limit int default 1,
  p_starts_at timestamptz default null, p_expires_at timestamptz default null,
  p_scope text default 'all_test_series', p_series_ids uuid[] default '{}',
  p_description text default null, p_activate boolean default true
) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Creating discounts');
  return null;
end $$;

-- update_discount: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.update_discount(p_id uuid, p_patch jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Editing discounts');
end $$;

-- set_discount_status: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.set_discount_status(p_id uuid, p_action text, p_note text default null) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Changing discount status');
end $$;

-- list_discount_history: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.list_discount_history(
  p_search text default null, p_event_type text default null, p_discount_id uuid default null,
  p_from date default null, p_to date default null, p_page int default 1, p_size int default 10
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- export_discount_redemptions: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.export_discount_redemptions(p_from date default null, p_to date default null)
returns table (code text, name text, coupon_code text, student text, series text,
               order_amount_inr numeric, discount_amount_inr numeric, final_amount_inr numeric,
               status text, redeemed_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- list_transactions: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.list_transactions(
  p_search text default null, p_from date default null, p_to date default null,
  p_educator_id uuid default null, p_series_id uuid default null,
  p_min_amount numeric default null, p_max_amount numeric default null, p_method text default null,
  p_sort text default 'newest', p_page int default 1, p_size int default 10
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- get_transaction_stats: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_transaction_stats(
  p_search text default null, p_from date default null, p_to date default null,
  p_educator_id uuid default null, p_series_id uuid default null,
  p_min_amount numeric default null, p_max_amount numeric default null, p_method text default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object('total_revenue_inr', 0, 'total_transactions', 0, 'avg_value_inr', 0);
end $$;

-- get_transaction_filter_options: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_transaction_filter_options() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object('educators', '[]'::jsonb, 'series', '[]'::jsonb, 'methods', '[]'::jsonb,
                            'min_amount_inr', null, 'max_amount_inr', null, 'first_date', null, 'last_date', null);
end $$;

-- get_transaction: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_transaction(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return null;
end $$;

-- export_transactions: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.export_transactions(
  p_search text default null, p_from date default null, p_to date default null,
  p_educator_id uuid default null, p_series_id uuid default null,
  p_min_amount numeric default null, p_max_amount numeric default null,
  p_method text default null, p_sort text default 'newest'
) returns table (transaction_id text, paid_at timestamptz, student text, student_email text,
                 test_series text, educator text, list_price_inr numeric, discount_inr numeric,
                 coupon text, amount_inr numeric, method text, gateway_payment_id text)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- list_pending_refunds: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.list_pending_refunds(p_page int default 1, p_size int default 20)
returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- list_refund_history: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.list_refund_history(
  p_status text default null, p_from date default null, p_to date default null,
  p_page int default 1, p_size int default 10
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- get_refund_stats: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_refund_stats() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object('pending_count', 0, 'pending_amount_inr', 0, 'approved_count', 0,
                            'approved_amount_inr', 0, 'rejected_count', 0, 'gateway_failed', 0);
end $$;

-- export_refunds: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.export_refunds(p_status text default null, p_from date default null, p_to date default null)
returns table (refund_id text, transaction_id text, student text, item_type text, item text, educator text,
               amount_inr numeric, reason text, requested_by text, requested_at timestamptz,
               status text, decided_by text, decided_at timestamptz, note text, gateway_status text)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- request_refund: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.request_refund(
  p_payment_id uuid, p_reason_code text default 'other', p_reason_text text default null, p_amount numeric default null
) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Requesting a refund');
  return null;
end $$;

-- approve_refund: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.approve_refund(p_id uuid, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Approving a refund');
  return null;
end $$;

-- reject_refund: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.reject_refund(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Rejecting a refund');
end $$;

-- get_financial_summary: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_financial_summary(
  p_range text default 'last_30_days', p_from date default null, p_to date default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  return jsonb_build_object(
    'range', jsonb_build_object('key', p_range, 'from', v_from, 'to', v_to),
    'gross_revenue_inr', 0, 'transactions', 0, 'refunds_inr', 0, 'payouts_paid_inr', 0,
    'net_revenue_inr', 0, 'platform_fees_inr', 0, 'pending_payouts_inr', 0,
    'payment_performance', jsonb_build_object('attempts', 0, 'successful', 0, 'failed', 0, 'success_rate_pct', null));
end $$;

-- get_revenue_trend: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_revenue_trend(
  p_range text default 'last_30_days', p_from date default null, p_to date default null,
  p_granularity text default 'auto'
) returns table (bucket date, revenue_inr numeric, refunds_inr numeric,
                 payouts_inr numeric, net_inr numeric, transactions int)
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date; g text;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  g := case when p_granularity in ('day', 'week', 'month') then p_granularity
            when (v_to - v_from) < 92  then 'day'
            when (v_to - v_from) < 400 then 'week'
            else 'month' end;
  return query
  select gs::date, 0::numeric, 0::numeric, 0::numeric, 0::numeric, 0
    from generate_series(date_trunc(g, v_from::timestamp), v_to::timestamp, ('1 ' || g)::interval) gs
   order by 1;
end $$;

-- get_financial_analytics: from 20261025120200_admin_rpc_commerce_stubs.sql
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

-- get_regional_summary: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_regional_summary(
  p_range text default 'last_30_days', p_from date default null, p_to date default null
) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  return jsonb_build_object(
    'range', jsonb_build_object('key', p_range, 'from', v_from, 'to', v_to),
    'regions_tracked', 0, 'institutions', 0, 'total_revenue_inr', 0,
    'top_region', null, 'avg_growth_pct', null);
end $$;

-- get_regional_trend: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_regional_trend(
  p_range text default 'last_30_days', p_from date default null, p_to date default null,
  p_state_code text default null
) returns table (bucket date, revenue_inr numeric, cumulative_inr numeric, transactions int)
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_from date; v_to date; g text;
begin
  perform public.adm_require_admin();
  select d_from, d_to into v_from, v_to from public.adm_resolve_date_range(p_range, p_from, p_to);
  g := case when (v_to - v_from) < 92 then 'day' when (v_to - v_from) < 400 then 'week' else 'month' end;
  return query
  select gs::date, 0::numeric, 0::numeric, 0
    from generate_series(date_trunc(g, v_from::timestamp), v_to::timestamp, ('1 ' || g)::interval) gs
   order by 1;
end $$;

-- get_revenue_by_region: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_revenue_by_region(
  p_range text default 'last_30_days', p_from date default null, p_to date default null, p_limit int default 10
) returns table (state_code text, region text, revenue_inr numeric, pct_of_max numeric, pct_of_total numeric)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- list_region_comparison: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.list_region_comparison(
  p_range text default 'last_30_days', p_from date default null, p_to date default null,
  p_search text default null, p_sort text default 'revenue_desc', p_page int default 1, p_size int default 8
) returns table (row_data jsonb, total_count bigint)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return;
end $$;

-- get_regional_filter_options: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.get_regional_filter_options() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  return jsonb_build_object('regions', jsonb_build_array(jsonb_build_object('code', 'all', 'name', 'All India')),
                            'ranges', public.adm_range_options());
end $$;

-- get_dashboard_revenue: from 20261025100600_admin_rpc_shell_dashboard.sql
create or replace function public.get_dashboard_revenue(p_days int default 60, p_granularity text default 'week')
returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  g      text := case when p_granularity in ('day', 'week', 'month') then p_granularity else 'week' end;
  v_to   date := (now() at time zone 'Asia/Kolkata')::date;
  v_from date := v_to - (greatest(coalesce(p_days, 60), 1) - 1);
begin
  perform public.adm_require_admin();
  return jsonb_build_object(
    'total_inr', 0, 'previous_inr', 0, 'change_pct', null::numeric,
    'series', coalesce((select jsonb_agg(jsonb_build_object('bucket', gs::date, 'revenue_inr', 0) order by gs)
                          from generate_series(date_trunc(g, v_from::timestamp), v_to::timestamp, ('1 ' || g)::interval) gs),
                       '[]'::jsonb));
end $$;

-- get_admin_nav: from 20261114090000_admin_qa_nov14.sql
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
    'refunds', 0,                                                                  -- STUB: needs payments model (F4)
    'callbacks', (select count(*) from public.callback_requests where status = 'new'),
    'moderation', (select count(*) from public.moderation_reports where status = 'pending'));
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'key', n.key, 'section', n.section, 'label', n.label, 'route', n.route, 'icon', n.icon,
             'badge', nullif((v_counts ->> n.badge_key)::int, 0)) order by n.sort_order)
      from public.admin_nav_items n where n.is_active), '[]'::jsonb);
end $$;

-- adm_report_enrollment: from 20261025120300_admin_rpc_reports.sql
create or replace function public.adm_report_enrollment(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with e as (
    select ase.id, ase.series_id, ase.student_id, ase.enrolled_at, ase.revoked_at is null as active
      from public.admin_series_enrollments ase
    union all
    select en.id, s.id, en.student_id, en.enrolled_at, en.is_active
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
           'amount_paid_inr', 0)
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

-- adm_report_test_series: from 20261025120300_admin_rpc_reports.sql
create or replace function public.adm_report_test_series(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with ed as (
    select se.series_id, string_agg(distinct se.educator_name, ', ') as names, array_agg(se.educator_id) as ids
      from public.adm_series_educators() se group by se.series_id
  ), enr as (
    select st.series_id, count(distinct st.student_id) as n from public.adm_series_students() st group by st.series_id
  )
  select jsonb_build_object(
           'title', r.title, 'subject', r.subject_name, 'status', r.status, 'pricing', r.pricing,
           'price_inr', r.price_inr, 'educators', ed.names,
           'created_on', (r.created_at at time zone 'Asia/Kolkata')::date,
           'enrollments', coalesce(enr.n, 0), 'revenue_inr', 0)
    from public.adm_series_rows() r
    left join ed on ed.series_id = r.id
    left join enr on enr.series_id = r.id
   where r.created_at >= p_from::timestamp at time zone 'Asia/Kolkata'
     and r.created_at <  (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
     and (p_f ->> 'subject_id' is null or r.subject_category_id = (p_f ->> 'subject_id')::uuid)
     and (p_f ->> 'status' is null or r.status = p_f ->> 'status')
     and (p_f ->> 'pricing' is null or r.pricing = p_f ->> 'pricing')
     and (p_f ->> 'educator_id' is null or (p_f ->> 'educator_id')::uuid = any (coalesce(ed.ids, '{}')))
   order by r.created_at desc;
$$;

-- adm_report_educators: from 20261025120300_admin_rpc_reports.sql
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
           'sales', 0, 'earnings_inr', 0)
    from b
   where b.joined_at >= p_from::timestamp at time zone 'Asia/Kolkata'
     and b.joined_at <  (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
     and (p_f ->> 'verification_status' is null or b.verification = p_f ->> 'verification_status')
     and (p_f ->> 'account_status' is null or b.account_status = p_f ->> 'account_status')
   order by b.joined_at desc;
$$;

-- adm_report_students: from 20261025120300_admin_rpc_reports.sql
create or replace function public.adm_report_students(p_from date, p_to date, p_f jsonb) returns setof jsonb
language sql stable security definer set search_path = public, extensions as $$
  with s as (
    select p.id, p.full_name, p.email, sp.grade, coalesce(st.account_status, 'active') as acct, p.created_at,
           (select count(*) from public.enrollments en where en.student_id = p.id)
           + (select count(*) from public.admin_series_enrollments ase where ase.student_id = p.id) as enr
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
                            'enrollments', s.enr, 'total_spent_inr', 0)
    from s
   where p_f ->> 'has_enrollment' is null
      or (p_f ->> 'has_enrollment' = 'yes' and s.enr > 0)
      or (p_f ->> 'has_enrollment' = 'no' and s.enr = 0)
   order by s.created_at desc;
$$;

drop function if exists public.adm_pay_regional_revenue(date, date);
drop function if exists public.adm_discount_json(uuid);
drop function if exists public.adm_discount_display_status(uuid);
drop function if exists public.adm_pay_ist_start(date);

-- --------------------------------------------- 20261206090200 (student RPCs)

-- student_get_series: from 20261026100200_student_rpc_series.sql
create or replace function public.student_get_series(p_series_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_uid    uuid := public.adm_student_uid();
  v_access record;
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

  return public.adm_series_card(p_series_id, v_uid) || jsonb_build_object(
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

-- student_enroll: from 20261026100200_student_rpc_series.sql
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
    -- STUB: needs payments model (F4)
    raise exception 'Paid test series cannot be bought yet.' using errcode = '0A000';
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

drop function if exists public.student_request_refund(uuid, text, text);
drop function if exists public.student_get_order(text);
drop function if exists public.student_my_orders(int, int);
drop function if exists public.student_validate_coupon(uuid, text);

-- ------------------------------------------- 20261206090100 (internal API)

-- mark_payment_paid: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.mark_payment_paid(
  p_payment_id uuid, p_gateway_payment_id text, p_method text default 'other',
  p_paid_at timestamptz default now(), p_platform_fee_inr numeric default 0
) returns text
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Marking a payment as paid');
  return null;
end $$;

-- mark_payment_refunded: from 20261025120200_admin_rpc_commerce_stubs.sql
create or replace function public.mark_payment_refunded(p_payment_id uuid, p_amount numeric default null, p_reason text default null)
returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.adm_require_admin();
  perform public.adm_payments_stub('Marking a payment as refunded');
end $$;

-- the stubs' grants (20261025120200)
revoke all on function public.mark_payment_paid(uuid, text, text, timestamptz, numeric) from public, anon, service_role;
revoke all on function public.mark_payment_refunded(uuid, numeric, text) from public, anon, service_role;
grant execute on function public.mark_payment_paid(uuid, text, text, timestamptz, numeric) to authenticated;
grant execute on function public.mark_payment_refunded(uuid, numeric, text) to authenticated;
drop function if exists public.adm_record_refund_result(uuid, boolean, text, text);
drop function if exists public.adm_record_webhook_event(text, text, text, jsonb);
drop function if exists public.adm_expire_stale_payments();
drop function if exists public.adm_fail_payment(text, text, text, text);
drop function if exists public.adm_complete_payment(text, text, text, text, integer, text);
drop function if exists public.adm_attach_gateway_order(uuid, text, text);
drop function if exists public.adm_create_pending_payment(uuid, uuid, text);
drop function if exists public.adm_pay_audit(uuid, text, uuid, jsonb, text);
drop function if exists public.adm_pay_notify(uuid, text, text, text, text, uuid);
drop function if exists public.adm_pay_order_json(uuid);
drop function if exists public.adm_pay_refund_block(uuid, uuid);
drop function if exists public.adm_pay_quote(uuid, uuid, text, boolean, uuid);
drop function if exists public.adm_pay_coupon_check(uuid, uuid, uuid, integer, uuid);
drop function if exists public.adm_pay_amounts(integer, integer);
drop function if exists public.adm_paise_inr(numeric);
drop function if exists public.adm_pay_setting(text);

-- ------------------------------------------------ 20261206090000 (tables)
drop table if exists public.payment_events;
drop table if exists public.discount_redemptions;
drop table if exists public.refund_requests;
drop table if exists public.payouts;
drop table if exists public.payments;
drop table if exists public.discount_events;
drop table if exists public.discount_series;
drop table if exists public.discounts;
drop sequence if exists public.adm_payment_code_seq;
drop sequence if exists public.adm_discount_code_seq;
drop sequence if exists public.adm_refund_code_seq;
drop sequence if exists public.adm_payout_code_seq;
-- settings this migration inserted (an admin-edited row has updated_by set and is kept)
delete from public.platform_settings
 where key in ('pay_gst_percent', 'pay_gst_inclusive', 'pay_platform_fee_percent', 'pay_refund_window_days',
               'pay_refund_requires_no_attempts', 'pay_pending_order_ttl_minutes', 'pay_currency')
   and updated_by is null;

commit;
