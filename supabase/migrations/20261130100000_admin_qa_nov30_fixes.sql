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
  -- no live user holds the email here, so it is free to register
  return jsonb_build_object('deleted', true, 'by_admin', coalesce(v_by_admin, false), 'email_free', true);
end $$;

revoke all on function public.public_account_notice(text) from public;
grant execute on function public.public_account_notice(text) to anon, authenticated;
