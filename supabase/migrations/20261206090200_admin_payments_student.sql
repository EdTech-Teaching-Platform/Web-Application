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
