-- =====================================================================
-- rollback_20261130090000_admin_qa_nov29_fixes.sql
-- Undoes supabase/migrations/20261130090000_admin_qa_nov29_fixes.sql:
-- drops public_account_notice and restores adm_account_delete_by_admin
-- verbatim from 20261129090000 (students only, no re-run). Deploy the previous
-- frontend and admin-delete-student first.
-- Run only with "approved:"; take a backup first.
-- =====================================================================
set search_path = public, extensions;
begin;

drop function if exists public.public_account_notice(text);

-- adm_account_delete_by_admin: verbatim from 20261129090000_admin_qa_nov28_fixes.sql
create or replace function public.adm_account_delete_by_admin(p_admin uuid, p_user uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_role text;
  v_id   uuid;
  v_why  text := nullif(left(btrim(coalesce(p_reason, '')), 1000), '');
  v_note constant text := 'Account deleted by an admin.';
  v_prev text;
begin
  if p_admin is null or p_user is null then raise exception 'Admin and user are required.' using errcode = '22023'; end if;
  if not public.adm_is_admin_user(p_admin) then
    raise exception 'Admin access required.' using errcode = '42501';
  end if;
  if p_admin = p_user then raise exception 'You can''t delete your own account here.' using errcode = '42501'; end if;
  select p.role into v_role from public.profiles p where p.id = p_user;
  if v_role is null then raise exception 'Student not found.' using errcode = 'P0002'; end if;
  if v_role <> 'student' or exists (select 1 from public.adm_admin_users a where a.user_id = p_user) then
    raise exception 'Only student accounts can be deleted here.' using errcode = '42501';
  end if;

  -- One record: close a pending request, or add a new one.
  update public.account_deletion_requests
     set status = 'approved', self_service = false, decided_at = now(), decided_by = p_admin,
         decision_note = coalesce(v_why, v_note)
   where user_id = p_user and status = 'pending'
  returning id into v_id;
  if v_id is null then
    insert into public.account_deletion_requests (user_id, role, reason, status, self_service, decided_at, decided_by, decision_note)
    values (p_user, 'student', null, 'approved', false, now(), p_admin, coalesce(v_why, v_note))
    returning id into v_id;
  end if;

  -- Stop all access at once (the Auth soft delete follows in the Edge Function).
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

  insert into public.audit_logs (actor_id, actor_role, action, target_type, target_id, before_state, after_state, reason)
  values (p_admin, 'admin', 'account.deleted_by_admin', 'user', p_user,
          jsonb_build_object('account_status', v_prev),
          jsonb_build_object('request_id', v_id, 'role', 'student'), v_why);

  return public.adm_account_deletion_json(v_id)
         || jsonb_build_object('user_id', p_user, 'role', 'student', 'self_service', false);
end $$;

revoke all on function public.adm_account_delete_by_admin(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.adm_account_delete_by_admin(uuid, uuid, text) to service_role;

commit;
