-- =====================================================================
-- supabase/tests/qa_nov29.sql
--
-- Tests for 20261130090000_admin_qa_nov29_fixes.sql.
-- LOCAL / DISPOSABLE DATABASE ONLY. Never run it against the lead's project:
-- it inserts fixture rows into auth.users and lead tables. Everything runs in
-- one transaction and is rolled back.
--
-- Covers
--   1. adm_account_delete_by_admin runs again on a deleted account (one
--      record, audited account.deletion_completed); educators are suspended
--   2. public_account_notice: anon can call it; nothing for unknown or live
--      emails; deleted (by an admin or by the user), and whether the email is
--      free; a re-registered email is live again
-- =====================================================================
begin;

create function pg_temp.expect_error(p_sql text, p_code text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlstate <> p_code then
      raise exception 'expected SQLSTATE % but got % (%) for: %', p_code, sqlstate, sqlerrm, p_sql;
    end if;
    return;
  end;
  raise exception 'expected SQLSTATE % but the call succeeded: %', p_code, p_sql;
end $$;

create function pg_temp.ok(p_cond boolean, p_what text) returns void
language plpgsql as $$
begin
  if not coalesce(p_cond, false) then raise exception 'FAILED: %', p_what; end if;
  raise notice 'ok: %', p_what;
end $$;

create function pg_temp.act_as(p_user uuid) returns void
language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;

create function pg_temp.id(p_key text) returns uuid
language sql as $$ select nullif(current_setting('test.' || p_key, true), '')::uuid $$;

create function pg_temp.remember(p_key text, p_id uuid) returns uuid
language sql as $$ select set_config('test.' || p_key, p_id::text, true)::uuid $$;

do $fx$
declare
  v_admin uuid := gen_random_uuid(); v_e1 uuid := gen_random_uuid(); v_s1 uuid := gen_random_uuid();
  v_s2 uuid := gen_random_uuid(); v_s3 uuid := gen_random_uuid(); u uuid;
begin
  foreach u in array array[v_admin, v_e1, v_s1, v_s2, v_s3] loop
    insert into auth.users (id, email) values (u, 'q29-' || u || '@test.local');
  end loop;
  insert into public.profiles (id, role, full_name, email) values
    (v_admin, 'admin', 'Q29 Admin', 'q29-' || v_admin || '@test.local'),
    (v_e1, 'educator', 'Asha', 'q29-' || v_e1 || '@test.local'),
    (v_s1, 'student', 'Riya', 'q29-' || v_s1 || '@test.local'),
    (v_s2, 'student', 'Kabir', 'q29-' || v_s2 || '@test.local'),
    (v_s3, 'student', 'Live', 'q29-' || v_s3 || '@test.local');
  insert into public.adm_admin_users (user_id) values (v_admin);
  insert into public.educator_profiles (user_id, full_name, phone, location, verification_status)
  values (v_e1, 'Asha', '9000000051', 'Pune', 'verified');
  perform public.adm_backfill_educator_approvals();
  perform pg_temp.remember('admin', v_admin); perform pg_temp.remember('e1', v_e1);
  perform pg_temp.remember('s1', v_s1); perform pg_temp.remember('s2', v_s2); perform pg_temp.remember('s3', v_s3);
end $fx$;

-- ------------------------------------------------ 1. delete again, educators
do $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  set local role service_role;
  v := public.adm_account_delete_by_admin(pg_temp.id('admin'), pg_temp.id('s1'), null);
  perform pg_temp.ok(not (v ->> 'already_deleted')::boolean, 'first delete: a new deletion');
  v := public.adm_account_delete_by_admin(pg_temp.id('admin'), pg_temp.id('s1'), null);
  perform pg_temp.ok((v ->> 'already_deleted')::boolean and v ->> 'status' = 'approved', 'second run: already deleted, same record');
  v := public.adm_account_delete_by_admin(pg_temp.id('admin'), pg_temp.id('e1'), 'Requested');
  reset role;
  perform pg_temp.ok((select count(*) from public.account_deletion_requests where user_id = pg_temp.id('s1')) = 1,
                     'one deletion record per account');
  perform pg_temp.ok(exists (select 1 from public.audit_logs where action = 'account.deletion_completed' and target_id = pg_temp.id('s1')),
                     'the second run is audited as account.deletion_completed');
  perform pg_temp.ok(v ->> 'role' = 'educator'
                     and (select account_status from public.educator_admin_state where user_id = pg_temp.id('e1')) = 'suspended',
                     'an educator can be deleted by an admin (suspended)');
end $$;

-- ------------------------------------------------ 2. public_account_notice
do $$
declare v jsonb;
begin
  -- the user deletes their own account
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  perform public.adm_account_delete_self(pg_temp.id('s2'), null);

  perform set_config('request.jwt.claims', json_build_object('role', 'anon')::text, true);
  set local role anon;
  v := public.public_account_notice('nobody@test.local');
  perform pg_temp.ok(v = '{"deleted": false}'::jsonb, 'unknown email: nothing');
  v := public.public_account_notice('q29-' || pg_temp.id('s3') || '@test.local');
  perform pg_temp.ok(v = '{"deleted": false}'::jsonb, 'a live account: nothing (the same as unknown)');
  v := public.public_account_notice('  Q29-' || pg_temp.id('s1') || '@TEST.local ');
  perform pg_temp.ok((v ->> 'deleted')::boolean and (v ->> 'by_admin')::boolean and not (v ->> 'email_free')::boolean,
                     'admin-deleted, sign-in still holding the email: deleted, by an admin, not free (case and spaces ignored)');
  v := public.public_account_notice('q29-' || pg_temp.id('s2') || '@test.local');
  perform pg_temp.ok((v ->> 'deleted')::boolean and not (v ->> 'by_admin')::boolean, 'self-deleted: deleted, not by an admin');
  v := public.public_account_notice('');
  perform pg_temp.ok(v = '{"deleted": false}'::jsonb, 'empty input: nothing');
  reset role;

  -- the Auth step frees the email (soft delete scrambles it)
  update auth.users set email = 'deleted+' || id || '@deleted.invalid' where id = pg_temp.id('s1');
  v := public.public_account_notice('q29-' || pg_temp.id('s1') || '@test.local');
  perform pg_temp.ok((v ->> 'email_free')::boolean, 'after the Auth delete: the email is free to register again');

  -- registered again with the same email: a live account, so nothing
  insert into auth.users (id, email) values ('00000000-0000-4000-8000-000000000029', 'q29-' || pg_temp.id('s1') || '@test.local');
  insert into public.profiles (id, role, full_name, email)
  values ('00000000-0000-4000-8000-000000000029', 'student', 'Riya again', 'q29-' || pg_temp.id('s1') || '@test.local');
  v := public.public_account_notice('q29-' || pg_temp.id('s1') || '@test.local');
  perform pg_temp.ok(v = '{"deleted": false}'::jsonb, 're-registered: a live account again, nothing');
end $$;

do $$ begin raise notice 'ok: all QA 29 Nov checks passed'; end $$;
rollback;
