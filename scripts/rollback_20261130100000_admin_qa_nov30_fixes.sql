-- rollback_20261130100000_admin_qa_nov30_fixes.sql
-- Restores public_account_notice verbatim from 20261130090000. Run only with "approved:".
set search_path = public, extensions;
begin;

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

revoke all on function public.public_account_notice(text) from public;
grant execute on function public.public_account_notice(text) to anon, authenticated;
commit;
