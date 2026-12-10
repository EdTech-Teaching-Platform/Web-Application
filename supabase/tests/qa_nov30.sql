-- =====================================================================
-- supabase/tests/qa_nov30.sql
--
-- Tests for 20261130100000_admin_qa_nov30_fixes.sql (public_account_notice),
-- including the 2026-12-06 edit: an email is free to register again only when
-- no Auth user holds the address any more.
-- LOCAL / DISPOSABLE DATABASE ONLY. Never run it against the lead's project:
-- it inserts fixture rows into auth.users and lead tables. Everything runs in
-- one transaction and is rolled back.
--
-- Covers
--   1. admin-deleted, Auth user only banned (still holds the address): deleted,
--      by an admin, NOT free
--   2. Auth soft delete that kept the address (deleted_at set, email not
--      scrambled): still NOT free (the address still exists in Auth)
--   3. Auth email scrambled / user removed: free
--   4. the same email registered again (new Auth user, no profile yet, i.e. an
--      unconfirmed sign-up): not deleted
--   5. self-deleted account still holding the address: deleted, not by an
--      admin, NOT free
-- =====================================================================
begin;

-- Supabase's auth.users has deleted_at; the local stub may not.
alter table auth.users add column if not exists deleted_at timestamptz;

create function pg_temp.ok(p_cond boolean, p_what text) returns void
language plpgsql as $$
begin
  if not coalesce(p_cond, false) then raise exception 'FAILED: %', p_what; end if;
  raise notice 'ok: %', p_what;
end $$;

create function pg_temp.id(p_key text) returns uuid
language sql as $$ select nullif(current_setting('test.' || p_key, true), '')::uuid $$;

create function pg_temp.mail(p_key text) returns text
language sql as $$ select 'q30-' || pg_temp.id(p_key) || '@test.local' $$;

create function pg_temp.notice(p_email text) returns jsonb
language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'anon')::text, true);
  set local role anon;
  v := public.public_account_notice(p_email);
  reset role;
  return v;
end $$;

do $fx$
declare
  v_admin uuid := gen_random_uuid(); v_a uuid := gen_random_uuid(); v_b uuid := gen_random_uuid();
  v_c uuid := gen_random_uuid(); u uuid;
begin
  foreach u in array array[v_admin, v_a, v_b, v_c] loop
    insert into auth.users (id, email) values (u, 'q30-' || u || '@test.local');
  end loop;
  insert into public.profiles (id, role, full_name, email) values
    (v_admin, 'admin', 'Q30 Admin', 'q30-' || v_admin || '@test.local'),
    (v_a, 'student', 'Banned only', 'q30-' || v_a || '@test.local'),
    (v_b, 'student', 'Soft deleted', 'q30-' || v_b || '@test.local'),
    (v_c, 'student', 'Self deleted', 'q30-' || v_c || '@test.local');
  insert into public.adm_admin_users (user_id) values (v_admin);
  perform set_config('test.admin', v_admin::text, true);
  perform set_config('test.a', v_a::text, true);
  perform set_config('test.b', v_b::text, true);
  perform set_config('test.c', v_c::text, true);

  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  perform public.adm_account_delete_by_admin(v_admin, v_a, null);
  perform public.adm_account_delete_by_admin(v_admin, v_b, null);
  perform public.adm_account_delete_self(v_c, null);
end $fx$;

do $$
declare v jsonb;
begin
  -- 1. the Auth user was only banned: it still holds the address
  v := pg_temp.notice(pg_temp.mail('a'));
  perform pg_temp.ok((v ->> 'deleted')::boolean and (v ->> 'by_admin')::boolean and not (v ->> 'email_free')::boolean,
                     'admin-deleted, banned only: deleted, by an admin, not free');

  -- 2. soft-deleted in Auth but the address was kept
  update auth.users set deleted_at = now() where id = pg_temp.id('b');
  v := pg_temp.notice(pg_temp.mail('b'));
  perform pg_temp.ok((v ->> 'deleted')::boolean and not (v ->> 'email_free')::boolean,
                     'soft-deleted Auth user still holding the address: not free');

  -- 3. the address is gone from Auth (scrambled), or the Auth user is removed
  update auth.users set email = 'deleted+' || id || '@deleted.invalid' where id = pg_temp.id('b');
  v := pg_temp.notice(pg_temp.mail('b'));
  perform pg_temp.ok((v ->> 'deleted')::boolean and (v ->> 'email_free')::boolean, 'address scrambled in Auth: free');
  -- (the profile FK keeps the row here; a null address stands in for a removed Auth user)
  update auth.users set email = null where id = pg_temp.id('a');
  v := pg_temp.notice(pg_temp.mail('a'));
  perform pg_temp.ok((v ->> 'email_free')::boolean, 'address no longer in Auth: free');

  -- 4. registered again: a new Auth user, no profile yet (unconfirmed sign-up)
  insert into auth.users (id, email) values ('00000000-0000-4000-8000-000000000030', upper(pg_temp.mail('a')));
  v := pg_temp.notice(pg_temp.mail('a'));
  perform pg_temp.ok(v = '{"deleted": false}'::jsonb, 'registered again (no profile yet): not deleted');

  -- 5. self-deleted, Auth user still holding the address
  v := pg_temp.notice(pg_temp.mail('c'));
  perform pg_temp.ok((v ->> 'deleted')::boolean and not (v ->> 'by_admin')::boolean and not (v ->> 'email_free')::boolean,
                     'self-deleted, address still in Auth: deleted, not by an admin, not free');
end $$;

do $$ begin raise notice 'ok: all QA 30 Nov checks passed'; end $$;
rollback;
