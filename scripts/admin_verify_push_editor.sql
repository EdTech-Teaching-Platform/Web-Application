-- =====================================================================
-- scripts/admin_verify_push_editor.sql   (GENERATED from supabase/migrations/2026*_(admin|student|feedback|educator)_*.sql)
--
-- Supabase SQL editor version of scripts/admin_verify_push.sql. Read-only.
-- The editor shows only the last statement's result, so this is ONE statement
-- returning one row per check: check_name, status ('PASS' / 'FAIL'), detail.
-- Every row must be PASS. For check 9, also compare the md5 in detail with the
-- 'lead_function_def' row of the before-snapshot (admin_snapshot_lead_editor.sql).
-- Needs pg_cron (check 10 reads cron.job).
-- Counts: 53 tables, 10 sequences, 427 function names.
-- =====================================================================
with our_tables(name) as (
  select unnest(array[
      'account_deletion_requests', 'adm_admin_users', 'admin_auth_events', 'admin_nav_items', 
      'admin_notes', 'admin_series_enrollments', 'ai_attempt_evaluations', 'ai_generated_questions', 
      'ai_test_jobs', 'answer_sheet_submissions', 'answer_upload_requests', 'answer_uploads', 
      'assignment_comments', 'assignment_history', 'assignment_notifications', 
      'assignment_status_progress', 'assignment_tests', 'attempt_proctor_events', 'attempt_reports', 
      'callback_activity', 'discount_events', 'discount_redemptions', 'discount_series', 'discounts', 
      'educator_admin_state', 'educator_invites', 'educator_onboarding', 'educator_upload_requests', 
      'notification_campaign_events', 'notification_campaigns', 'notification_recipients', 
      'payment_events', 'payments', 'payouts', 'question_similarity_matches', 'quiz_admin', 
      'quiz_question_admin', 'refund_requests', 'regions', 'report_runs', 'report_types', 
      'series_requests', 'student_block_history', 'students', 'test_asset_upload_requests', 
      'test_assignments', 'test_feedback', 'test_sections', 'test_series_admin', 'user_geo', 
      'user_sessions', 'written_answer_grades', 'written_evaluations'
    ]::text[])
), our_seqs(name) as (
  select unnest(array[
      'adm_assignment_code_seq', 'adm_callback_code_seq', 'adm_discount_code_seq', 
      'adm_educator_code_seq', 'adm_payment_code_seq', 'adm_payout_code_seq', 'adm_refund_code_seq', 
      'adm_request_code_seq', 'adm_series_code_seq', 'adm_student_code_seq'
    ]::text[])
), our_funcs(name) as (
  select unnest(array[
      'account_cancel_deletion_request', 'account_get_deletion_request', 'account_request_deletion', 
      'add_admin_note', 'add_callback_note', 'adm_account_delete_by_admin', 'adm_account_delete_self', 
      'adm_account_deletion_json', 'adm_actor_kind', 'adm_actor_role', 'adm_ai_eval_complete', 
      'adm_ai_eval_context', 'adm_ai_eval_fail', 'adm_ai_pending_question_ids', 
      'adm_answer_upload_access', 'adm_answer_upload_grace', 'adm_answer_upload_json', 
      'adm_answer_upload_problem', 'adm_answer_upload_window', 'adm_apply_test_fields', 'adm_asg_log', 
      'adm_asg_notify', 'adm_assert_question_type_allowed', 'adm_assignment_rows', 
      'adm_assignment_test_payload', 'adm_assignment_test_progress', 'adm_attach_gateway_order', 
      'adm_attempt_deadline', 'adm_attempt_latest_answers', 'adm_attempt_question_order', 'adm_audit', 
      'adm_authorize_document_access', 'adm_backfill_educator_approvals', 
      'adm_backfill_educator_state', 'adm_backfill_rejected_inactive', 'adm_callback_assign_code', 
      'adm_callback_rows', 'adm_callback_source_key', 'adm_campaign_category', 'adm_campaign_row', 
      'adm_can_create_series', 'adm_can_manage_series', 'adm_claim_asset_upload_slot', 
      'adm_claim_educator_upload_slot', 'adm_complete_assignments_for_quiz', 
      'adm_complete_assignments_for_series', 'adm_complete_payment', 'adm_copy_quiz', 
      'adm_create_pending_payment', 'adm_cumulative_counts', 'adm_current_session_id', 
      'adm_delete_quiz', 'adm_delete_series_quizzes', 'adm_detect_repeated_questions', 
      'adm_discount_display_status', 'adm_discount_json', 'adm_educator_action_for', 
      'adm_educator_actions', 'adm_educator_assignment_json', 'adm_educator_base', 
      'adm_educator_clean', 'adm_educator_decision_state', 'adm_educator_documents_json', 
      'adm_educator_effective_state', 'adm_educator_form', 'adm_educator_review_state', 
      'adm_educator_series_ids', 'adm_educator_status_json', 'adm_educator_students', 
      'adm_educator_validate', 'adm_educator_verification_key', 'adm_educator_verified', 
      'adm_eligible_educators', 'adm_end_user_sessions', 'adm_ensure_educator_state', 
      'adm_ensure_series_admin', 'adm_ensure_student', 'adm_expire_stale_payments', 'adm_fail_payment', 
      'adm_feedback_row', 'adm_finalize_attempt', 'adm_grade_matches', 'adm_grading_candidate', 
      'adm_house_course_id', 'adm_initials', 'adm_insert_options', 'adm_insert_question', 
      'adm_insert_questions_bulk', 'adm_is_account_blocked', 'adm_is_admin_user', 'adm_is_educator', 
      'adm_is_platform_admin', 'adm_is_service_role', 'adm_is_subjective_type', 
      'adm_is_verified_educator', 'adm_like', 'adm_list_admins', 'adm_live_series', 
      'adm_map_question_type', 'adm_new_house_series', 'adm_norm_text', 'adm_normalize_phone', 
      'adm_notify_educator_verification', 'adm_notify_series_decision', 'adm_open_assignment_count', 
      'adm_paise_inr', 'adm_pay_amounts', 'adm_pay_audit', 'adm_pay_coupon_check', 'adm_pay_ist_start', 
      'adm_pay_notify', 'adm_pay_order_json', 'adm_pay_quote', 'adm_pay_refund_block', 
      'adm_pay_regional_revenue', 'adm_pay_setting', 'adm_payments_stub', 'adm_phone_display', 
      'adm_publish_campaign', 'adm_publish_series_core', 'adm_publish_test_series', 
      'adm_question_grading_key', 'adm_question_is_subjective', 'adm_question_json', 
      'adm_question_options', 'adm_quiz_series', 'adm_range_options', 'adm_rebuild_attempt_report', 
      'adm_record_refund_result', 'adm_record_user_ban', 'adm_record_webhook_event', 
      'adm_regrade_quiz', 'adm_report_bucket', 'adm_report_educators', 'adm_report_enrollment', 
      'adm_report_students', 'adm_report_test_series', 'adm_report_with_images', 'adm_require_admin', 
      'adm_require_attempt_grader', 'adm_require_author', 'adm_require_educator', 'adm_require_quiz', 
      'adm_require_series', 'adm_require_series_access', 'adm_require_series_access_or_new', 
      'adm_require_series_owner', 'adm_require_verified_educator', 'adm_resolve_audience', 
      'adm_resolve_date_range', 'adm_review_match', 'adm_series_card', 'adm_series_content_problem', 
      'adm_series_educators', 'adm_series_is_independent_educator', 'adm_series_json', 
      'adm_series_name_taken', 'adm_series_publish_problem', 'adm_series_review_json', 
      'adm_series_rows', 'adm_series_students', 'adm_series_tracker_rows', 
      'adm_series_tracker_rows_ext', 'adm_set_educator_state', 'adm_set_series_availability', 
      'adm_sheet_files_json', 'adm_sheet_problem', 'adm_stat_card', 'adm_student_is_blocked', 
      'adm_student_is_enrolled', 'adm_student_series', 'adm_student_uid', 'adm_student_writer_uid', 
      'adm_subject_category', 'adm_sync_series_to_lead', 'adm_test_asset_path', 'adm_test_json', 
      'adm_test_window', 'adm_text_answer', 'adm_ticket_rows', 'adm_touch_updated_at', 
      'adm_tpa_attempts', 'adm_tpa_tests', 'adm_ui_question_type', 'adm_update_options_in_place', 
      'adm_user_ban_check', 'adm_validate_campaign', 'adm_validate_quiz_for_publish', 
      'adm_written_question', 'adm_written_recompute', 'adm_written_report_trigger', 
      'adm_written_sync_report', 'adm_written_sync_rows', 'approve_educator_series', 'approve_refund', 
      'archive_notification', 'assign_request', 'assign_support_ticket', 'block_student', 
      'cancel_assignment', 'clear_done_notes', 'create_assignments', 'create_discount', 
      'create_educator_invites', 'create_notification', 'create_question', 'create_question_option', 
      'create_test', 'create_test_section', 'create_test_series', 'delete_admin_note', 
      'delete_draft_notification', 'delete_educator', 'delete_question', 'delete_question_option', 
      'delete_test', 'delete_test_section', 'delete_test_series', 'detect_repeated_questions', 
      'discard_wizard_draft', 'dismiss_match', 'dispatch_due_notifications', 'duplicate_test', 
      'duplicate_test_series', 'educator_add_assignment_comment', 'educator_add_assignment_test', 
      'educator_get_assignment', 'educator_get_dashboard', 'educator_get_onboarding', 
      'educator_get_profile', 'educator_get_stats', 'educator_get_status', 
      'educator_list_assignment_notifications', 'educator_list_assignments', 
      'educator_mark_all_assignment_notifications_read', 'educator_mark_assignment_notification_read', 
      'educator_register_document', 'educator_remove_document', 'educator_save_onboarding_step', 
      'educator_start_assignment', 'educator_start_onboarding', 'educator_submit_onboarding', 
      'educator_submit_series_for_approval', 'educator_update_profile', 'estimate_audience', 
      'export_callback_report', 'export_discount_redemptions', 'export_refunds', 'export_report_csv', 
      'export_tpa_rows', 'export_transactions', 'extend_deadline', 'flag_match_confirmed', 
      'generate_report', 'get_admin_dashboard', 'get_admin_me', 'get_admin_nav', 
      'get_assignment_detail', 'get_callback_filter_options', 'get_callback_request', 
      'get_callback_stats', 'get_dashboard_header', 'get_dashboard_revenue', 'get_dashboard_stats', 
      'get_discount', 'get_discount_analytics', 'get_discount_stats', 'get_educator_detail', 
      'get_educator_stats', 'get_financial_analytics', 'get_financial_range_options', 
      'get_financial_summary', 'get_match_counts', 'get_moderation_filter_options', 
      'get_moderation_item', 'get_moderation_stats', 'get_my_unread_notification_count', 
      'get_notification', 'get_notification_filter_options', 'get_notification_stats', 
      'get_pending_educator_verifications', 'get_refund_stats', 'get_regional_filter_options', 
      'get_regional_summary', 'get_regional_trend', 'get_report_builder_options', 
      'get_report_filter_options', 'get_report_run', 'get_revenue_by_region', 'get_revenue_trend', 
      'get_series_approvals', 'get_series_tracker_detail', 'get_student_detail', 'get_student_stats', 
      'get_students_by_region', 'get_support_ticket', 'get_support_ticket_stats', 'get_test_series', 
      'get_test_series_stats', 'get_top_series', 'get_tpa_filter_options', 'get_tpa_leaderboard', 
      'get_tpa_series_engagement', 'get_tpa_subject_scores', 'get_tpa_summary', 
      'get_tpa_test_comparison', 'get_tracker_stats', 'get_transaction', 
      'get_transaction_filter_options', 'get_transaction_stats', 'global_search', 
      'grading_get_attempt', 'grading_list_attempts', 'grading_save', 'list_account_deletion_requests', 
      'list_active_sessions', 'list_assignable_educators', 'list_assignments', 'list_auth_events', 
      'list_callback_requests', 'list_discount_history', 'list_discounts', 'list_educator_documents', 
      'list_educators', 'list_eligible_educators', 'list_moderation_items', 'list_my_notes', 
      'list_notifications', 'list_pending_refunds', 'list_pending_series_approvals', 
      'list_refund_history', 'list_region_comparison', 'list_repeated_matches', 'list_series_options', 
      'list_series_requests', 'list_series_tracker', 'list_students', 'list_support_tickets', 
      'list_test_series', 'list_transactions', 'log_export', 'mark_all_notifications_read', 
      'mark_match_reviewed', 'mark_notification_read', 'mark_payment_paid', 'mark_payment_refunded', 
      'preview_notification', 'public_account_notice', 'public_get_series', 'public_list_series', 
      'publish_notification', 'purge_expired_report_results', 'purge_old_admin_auth_events', 
      'reassign_educator', 'record_email_results', 'record_login', 'record_logout', 
      'register_educator', 'reject_educator_series', 'reject_refund', 'reject_request', 
      'release_scheduled_series', 'reply_support_ticket', 'request_refund', 
      'resolve_account_deletion_request', 'review_educator_document', 'review_submission', 
      'revoke_user_sessions', 'save_wizard_draft', 'series_name_exists', 'set_callback_status', 
      'set_discount_status', 'set_educator_account_status', 'set_educator_verification', 
      'set_moderation_status', 'set_support_ticket_priority', 'set_support_ticket_status', 
      'set_test_status', 'sign_out_other_devices', 'start_review', 'student_ai_eval_request', 
      'student_ai_eval_status', 'student_answer_upload_slot', 'student_dashboard', 'student_enroll', 
      'student_get_account_status', 'student_get_order', 'student_get_report', 'student_get_series', 
      'student_get_stats', 'student_get_test_intro', 'student_list_answer_uploads', 
      'student_list_notifications', 'student_list_series', 'student_log_proctor_event', 
      'student_mark_all_notifications_read', 'student_mark_notification_read', 'student_my_feedback', 
      'student_my_history', 'student_my_orders', 'student_my_series', 'student_register_answer_upload', 
      'student_register_sheet_upload', 'student_remove_answer_upload', 'student_remove_sheet_upload', 
      'student_request_refund', 'student_save_answer', 'student_sheet_status', 
      'student_sheet_upload_slot', 'student_start_attempt', 'student_submit_answer_sheet', 
      'student_submit_attempt', 'student_submit_feedback', 'student_validate_coupon', 
      'submit_callback_request', 'toggle_admin_note', 'touch_session', 'unblock_student', 
      'update_admin_note', 'update_assignment_requirements', 'update_discount', 'update_question', 
      'update_question_option', 'update_test', 'update_test_section', 'update_test_series', 
      'upsert_test_series_full'
    ]::text[])
), our_procs as (
  select p.oid, p.proname, p.prosecdef, p.proconfig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname in (select name from our_funcs)
), our_rels as (
  select c.oid, c.relname, c.relrowsecurity
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and c.relname in (select name from our_tables)
), checks as (
  select 1 as ord, '1. our tables and sequences exist' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select name from our_tables where to_regclass('public.' || name) is null
           union all select name from our_seqs where to_regclass('public.' || name) is null) s(x)
  union all
  select 2 as ord, '2. our functions exist' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select f.name from our_funcs f where not exists (select 1 from our_procs p where p.proname = f.name)) s(x)
  union all
  select 3 as ord, '3. RLS enabled on our tables' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select relname from our_rels where not relrowsecurity) s(x)
  union all
  select 4 as ord, '4. anon / authenticated have no table privileges on our tables' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select r.relname || ':' || g.role || ':' || v.priv
              from our_rels r
             cross join unnest(array['anon', 'authenticated']) as g(role)
             cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE']) as v(priv)
             where has_table_privilege(g.role, r.oid, v.priv)) s(x)
  union all
  select 5 as ord, '5. anon can execute only submit_callback_request and public_*' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select oid::regprocedure::text from our_procs
             where has_function_privilege('anon', oid, 'execute') and proname not in ('submit_callback_request', 'public_list_series', 'public_get_series', 'public_account_notice')) s(x)
  union all
  select 6 as ord, '6. internal adm_ helpers not executable by authenticated' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select p.oid::regprocedure::text
              from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'public' and p.proname like 'adm\_%'
               and p.proname <> all (array[
      'adm_is_platform_admin', 'adm_publish_test_series', 'adm_list_admins', 'adm_is_educator', 
      'adm_is_verified_educator', 'adm_actor_kind', 'adm_claim_educator_upload_slot', 
      'adm_authorize_document_access', 'adm_claim_asset_upload_slot', 'adm_user_ban_check', 
      'adm_record_user_ban', 'adm_answer_upload_access', 'adm_educator_students'
    ]::text[])
               and has_function_privilege('authenticated', p.oid, 'execute')) s(x)
  union all
  select 7 as ord, '7. server-only functions not executable by authenticated' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select oid::regprocedure::text from our_procs
             where proname = any (array[
      'release_scheduled_series', 'dispatch_due_notifications', 'purge_expired_report_results', 
      'purge_old_admin_auth_events', 'record_email_results', 'register_educator', 'mark_payment_paid', 
      'mark_payment_refunded'
    ]::text[])
               and has_function_privilege('authenticated', oid, 'execute')) s(x)
  union all
  select 8.1 as ord, '8a. our functions pin search_path' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select oid::regprocedure::text from our_procs
             where not exists (select 1 from unnest(coalesce(proconfig, '{}')) c where c like 'search_path=%')) s(x)
  union all
  select 8.2 as ord, '8b. browser RPCs (non-adm_) are SECURITY DEFINER' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select oid::regprocedure::text from our_procs where proname not like 'adm\_%' and not prosecdef) s(x)
  union all
  select 9, '9. lead publish_test_series(uuid, boolean) present (compare md5 with before-snapshot)',
         case when f.oid is null then 'FAIL' else 'PASS' end,
         case when f.oid is null then 'not found'
              else 'md5=' || md5(pg_get_functiondef(f.oid)) || ' owner=' || pg_get_userbyid(p.proowner)
                   || ' acl=' || coalesce(p.proacl::text, 'default') end
    from (select to_regprocedure('public.publish_test_series(uuid,boolean)')::oid as oid) f
    left join pg_proc p on p.oid = f.oid
  union all
  select 10 as ord, '10. the 6 adm_ cron jobs exist and are active (run scripts/admin_payments_cron.sql first)' as check_name,
         case when count(*) = 0 then 'PASS' else 'FAIL' end as status,
         coalesce(string_agg(x, ', ' order by x), 'ok') as detail
    from (select e.name || case when j.jobid is null then ' missing' else ' inactive' end
              from unnest(array[
      'adm_detect_repeated_questions', 'adm_dispatch_due_notifications', 'adm_expire_stale_payments', 
      'adm_purge_expired_report_results', 'adm_purge_old_admin_auth_events', 
      'adm_release_scheduled_series'
    ]::text[]) as e(name)
              left join cron.job j on j.jobname = e.name
             where j.jobid is null or not j.active) s(x)
  union all
  select 11.1, '11a. house course exists',
         case when count(*) = 1 then 'PASS' else 'FAIL' end,
         coalesce(string_agg(id::text || ' status=' || status::text, ', '), 'not found')
    from public.courses where slug = 'platform-test-series-house'
  union all
  select 11.2, '11b. platform_settings rows exist',
         case when count(*) = 9 then 'PASS' else 'FAIL' end,
         count(*) || ' of 9: ' || coalesce(string_agg(key, ', ' order by key), 'none')
    from public.platform_settings where key in ('admin_house_course_id', 'dashboard_quote', 'pay_gst_percent', 'pay_gst_inclusive', 'pay_platform_fee_percent', 'pay_refund_window_days', 'pay_refund_requires_no_attempts', 'pay_pending_order_ttl_minutes', 'pay_currency')
  union all
  select 12, 'Summary',
         case when (select count(*) from our_rels) = 53
               and (select count(distinct proname) from our_procs) = 427 then 'PASS' else 'FAIL' end,
         (select count(*) from our_rels) || ' of 53 tables, '
           || (select count(distinct proname) from our_procs) || ' of 427 function names, '
           || (select count(*) from our_procs) || ' overloads'
)
select check_name, status, detail from checks order by ord;
