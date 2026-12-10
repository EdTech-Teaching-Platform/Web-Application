-- =====================================================================
-- scripts/admin_payments_cron.sql
--
-- Schedules the payments-core housekeeping job. Run it in the SQL editor
-- AFTER the four 20261206090* payments migrations are applied. Safe to run
-- twice: the job is unscheduled by name (only if it exists) and scheduled again.
--     adm_expire_stale_payments   */5 * * * *   adm_expire_stale_payments()
--       expires created/pending orders past expires_at
--       (pay_pending_order_ttl_minutes) and releases their coupon reservations.
--
-- Lead objects read / written
--   cron.job: reads; unschedules / schedules ONLY the job name above.
--
-- Assumptions
--   * pg_cron is already enabled (20261025120800_admin_cron.sql needed it).
--   * The job runs as the role running this script (postgres), which may
--     execute adm_expire_stale_payments (service_role and postgres only).
--
-- ROLLBACK
--   select cron.unschedule(j.jobid) from cron.job j where j.jobname = 'adm_expire_stale_payments';
-- =====================================================================
set search_path = public, extensions;

do $$
begin
  if not exists (select 1 from pg_extension where extname = 'pg_cron') then
    raise exception 'Payments cron: the pg_cron extension is not enabled.' using errcode = 'P0001';
  end if;
  if to_regprocedure('public.adm_expire_stale_payments()') is null then
    raise exception 'Payments cron: apply 20261206090100_admin_payments_internal.sql first.' using errcode = 'P0001';
  end if;
  perform cron.unschedule(j.jobid) from cron.job j where j.jobname = 'adm_expire_stale_payments';
  perform cron.schedule('adm_expire_stale_payments', '*/5 * * * *', 'select public.adm_expire_stale_payments()');
end $$;

select jobname, schedule, command, active from cron.job where jobname = 'adm_expire_stale_payments';
