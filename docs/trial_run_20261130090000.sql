-- Trial for supabase/migrations/20261130090000_admin_qa_nov29_fixes.sql ONLY (needs 20261129090000 applied).
-- Paste all of it into the SQL editor and run: expect "Success. No rows returned".
-- Everything is rolled back (the last line of this file is "rollback;").
begin;

-- =====================================================================
-- 20261130090000_admin_qa_nov29_fixes.sql
--
-- QA 29 Nov: deleted accounts. Needs 20261129090000.
--   * adm_account_delete_by_admin (replaced; ours, 20261129090000; edits
--     marked "-- 20261130090000"):
--       - can run again on an account that is already deleted (an approved
--         account_deletion_requests row): no second record, the block is
--         re-checked, so the admin-delete-student Edge Function can finish
--         the Auth step for accounts that were only blocked and banned
--         (Deletion Requests "Approve", or an earlier failed Auth delete);
--       - educators too (suspended, as adm_account_delete_self does).
--   * New: public_account_notice(text) (anon + authenticated): for the sign-in,
--     forgot-password and sign-up screens, whether an email belongs only to
--     deleted accounts, whether an admin deleted it, and whether the address is
--     free to register again. It says nothing about an email that has a live
--     account or no account at all.
--
-- No table, lead table, RLS or policy change.
-- ROLLBACK: scripts/rollback_20261130090000_admin_qa_nov29_fixes.sql
-- =====================================================================
set search_path = public, extensions;

do $pre$
declare v_problems text[] := '{}';
begin
  if to_regprocedure('public.adm_account_delete_by_admin(uuid,uuid,text)') is null then
    v_problems := v_problems || 'apply 20261129090000 first'::text;
  end if;
  if to_regprocedure('public.adm_set_educator_state(uuid,text,text,uuid)') is null then
    v_problems := v_problems || 'missing public.adm_set_educator_state(uuid,text,text,uuid)'::text;
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname = 'public_account_notice') then
    v_problems := v_problems || 'function public.public_account_notice already exists'::text;
  end if;
  if cardinality(v_problems) > 0 then raise exception 'QA 29 Nov preflight: %', array_to_string(v_problems, '; '); end if;
end $pre$;

-- adm_account_delete_by_admin: from 20261129090000_admin_qa_nov28_fixes.sql,
-- with the marked 20261130090000 edits.
create or replace function public.adm_account_delete_by_admin(p_admin uuid, p_user uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_role text;
  v_id   uuid;
  v_why  text := nullif(left(btrim(coalesce(p_reason, '')), 1000), '');
  v_note constant text := 'Account deleted by an admin.';
  v_prev text;
  v_again boolean := false;   -- 20261130090000
begin
  if p_admin is null or p_user is null then raise exception 'Admin and user are required.' using errcode = '22023'; end if;
  if not public.adm_is_admin_user(p_admin) then
    raise exception 'Admin access required.' using errcode = '42501';
  end if;
  if p_admin = p_user then raise exception 'You can''t delete your own account here.' using errcode = '42501'; end if;
  select p.role into v_role from public.profiles p where p.id = p_user;
  if v_role is null then raise exception 'Account not found.' using errcode = 'P0002'; end if;
  -- 20261130090000: students and educators
  if v_role not in ('student', 'educator') or exists (select 1 from public.adm_admin_users a where a.user_id = p_user) then
    raise exception 'Only student and educator accounts can be deleted here.' using errcode = '42501';
  end if;

  -- 20261130090000: already deleted -> keep that record (this run finishes the Auth step)
  select r.id into v_id from public.account_deletion_requests r
   where r.user_id = p_user and r.status = 'approved' order by r.decided_at desc nulls last limit 1;
  v_again := v_id is not null;

  if not v_again then
    -- One record: close a pending request, or add a new one.
    update public.account_deletion_requests
       set status = 'approved', self_service = false, decided_at = now(), decided_by = p_admin,
           decision_note = coalesce(v_why, v_note)
     where user_id = p_user and status = 'pending'
    returning id into v_id;
    if v_id is null then
      insert into public.account_deletion_requests (user_id, role, reason, status, self_service, decided_at, decided_by, decision_note)
      values (p_user, v_role, null, 'approved', false, now(), p_admin, coalesce(v_why, v_note))
      returning id into v_id;
    end if;
  end if;

  -- Stop all access at once (the Auth soft delete follows in the Edge Function).
  if v_role = 'student' then
    perform public.adm_ensure_student(p_user);
    select account_status into v_prev from public.students where id = p_user for update;
    if v_prev is distinct from 'blocked' then
      update public.students
         set account_status = 'blocked', blocked_reason = v_note, blocked_at = now(), blocked_by = p_admin
       where id = p_user;
      insert into public.student_block_history (student_id, action, reason, by_admin)
      values (p_user, 'blocked', v_note, p_admin);
    end if;
    perform public.adm_end_user_sessions(p_user, 'account_deleted');
  else
    -- 20261130090000: educators are suspended. p_actor = the educator, as in
    -- adm_account_delete_self (no action-matrix check; audited below).
    select account_status into v_prev from public.educator_admin_state where user_id = p_user;
    if v_prev is distinct from 'suspended' then
      perform public.adm_set_educator_state(p_user, 'suspended', v_note, p_user);
    end if;
  end if;

  insert into public.audit_logs (actor_id, actor_role, action, target_type, target_id, before_state, after_state, reason)
  values (p_admin, 'admin', case when v_again then 'account.deletion_completed' else 'account.deleted_by_admin' end,   -- 20261130090000
          'user', p_user,
          jsonb_build_object('account_status', v_prev),
          jsonb_build_object('request_id', v_id, 'role', v_role), v_why);

  return public.adm_account_deletion_json(v_id)
         || jsonb_build_object('user_id', p_user, 'role', v_role, 'self_service', false, 'already_deleted', v_again);   -- 20261130090000
end $$;

-- For the sign-in, forgot-password and sign-up screens. Only describes an
-- email whose every student / educator profile is deleted (an approved
-- deletion request); otherwise {deleted: false}, the same as for an unknown
-- email, so it reveals nothing about live accounts.
-- -> {deleted, by_admin, email_free}
--    by_admin: an admin deleted it (not the user)
--    email_free: no live sign-in uses the address, so it can register again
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
  return jsonb_build_object(
    'deleted', true,
    'by_admin', coalesce(v_by_admin, false),
    -- deleted_at read through to_jsonb: the column exists on Supabase's auth.users
    'email_free', not exists (select 1 from auth.users u
                               where lower(u.email) = v_email and (to_jsonb(u) ->> 'deleted_at') is null));
end $$;

revoke all on function public.adm_account_delete_by_admin(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.adm_account_delete_by_admin(uuid, uuid, text) to service_role;
revoke all on function public.public_account_notice(text) from public;
grant execute on function public.public_account_notice(text) to anon, authenticated;

rollback;
