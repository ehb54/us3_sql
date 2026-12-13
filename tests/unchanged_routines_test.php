<?php
// Every routine this change does not list is byte-identical to the SQL it started from.

// Routines this change adds or changes on purpose.
function changed_routines()
{
  return array(
    // GMP workflow, signing and evidence
    'add_autoflow_record', 'add_autoflow_record_datadisk', 'add_autoflow_record_dev', 'add_autoflow_record_dev_old',
    'add_autoflow_stages_record', 'delete_autoflow_analysis_history_records_by_autoflowID',
    'delete_autoflow_failed_record', 'delete_autoflow_history_record', 'delete_autoflow_intensity_record',
    'delete_autoflow_model_links_records_by_autoflowID', 'delete_autoflow_record', 'delete_autoflow_stages_record',
    'delete_autoflow_status_record', 'delete_gmp_review_record_by_id', 'new_autoflowStatusSkipOptima_record',
    'new_autoflowStatusStopOptima_record', 'new_autoflow_gmp_report_record',
    'update_autoflowStatusAnalysisCancel_record', 'update_autoflowStatusSkipOptima_record',
    'update_autoflowStatusStopOptima_record', 'update_autoflow_analysis_record_at_deletion',
    'update_autoflow_analysis_record_at_deletion_other_wvl', 'update_autoflow_at_analysis',
    'update_autoflow_at_edit_data', 'update_autoflow_at_lims_import', 'update_autoflow_at_lims_import_dataDisk',
    'update_autoflow_at_live_update', 'update_autoflow_at_live_update_expaborted',
    'update_autoflow_at_live_update_expaborted_remotely', 'update_autoflow_at_live_update_optics_types_failed',
    'update_autoflow_at_live_update_radiicorr', 'update_autoflow_at_report', 'update_autoflow_at_reset_live_update',
    'gmp_evidence_verify', 'gmp_signing_summary', 'us3_delete_guard', 'us3_esign_run_id', 'us3_gmp_actor',
    'us3_gmp_assignee_ok', 'us3_gmp_completed', 'us3_gmp_complete_role_changed', 'us3_gmp_entry_id',
    'us3_gmp_label_signed', 'us3_gmp_lists_equal', 'us3_gmp_lists_problem', 'us3_gmp_list_has', 'us3_gmp_refuse',
    'us3_gmp_report_reader', 'us3_gmp_roles_kept', 'us3_gmp_run_protected', 'us3_gmp_signed_count',
    'us3_gmp_signed_field', 'us3_gmp_signed_key', 'us3_gmp_signed_preserved', 'us3_gmp_stored_level',
    'us3_gmp_to_sign_count', 'us3_report_guard', 'us3_report_run_id', 'us3_request_run_id', 'us3_run_authority',
    'us3_run_exists', 'us3_run_guard', 'us3_run_id', 'us3_run_signer', 'us3_stage_guard', 'us3_stage_recover_audit',
    'us3_stage_reset_guard',
    // Claims and the run lock
    'claim_lifetime_seconds', 'claim_clock_utc', 'claim_stage_valid', 'claim_is_free', 'claim_is_owned', 'claim_is_expired',
    'claim_owner', 'claim_person', 'claim_read_for_update', 'claim_write', 'claim_action', 'claim_take', 'claim_takeover',
    'claim_renew', 'claim_release', 'claim_verify', 'claim_break', 'config',
    'new_autoflow_history_record', 'delete_autoflow_record_by_id',
    // Status changes and VEL-MWL channel procedures for use inside a transaction
    'autoflow_status_expect', 'update_autoflow_at_live_update_from', 'update_autoflow_at_lims_import_from',
    'update_autoflow_at_lims_import_dataDisk_from', 'update_autoflow_at_edit_data_from',
    'update_autoflow_at_analysis_from', 'update_autoflow_at_report_from', 'update_autoflow_at_reset_live_update_from',
    'velmwl_row_for_update', 'update_autoflowAnalysisVelMwl_channel_decision_in_txn',
    'update_autoflowAnalysisVelMwl_channel_filename_in_txn', 'update_autoflowAnalysisVelMwl_channel_2dsaModel_in_txn',
    'update_autoflowAnalysisVelMwl_channel_prepDone_in_txn', 'reset_autoflowAnalysisVelMwl_channel_incomplete_in_txn',
    // Atomic GMP run creation and failed-run reset
    'save_gmp_run', 'reset_gmp_run', 'gmp_run_capabilities',
    // Atomic solution save and the constituent deletes that share its locks
    'solution_save_core', 'save_solution', 'save_solution_in_import', 'solution_save_capabilities',
    'delete_buffer', 'delete_analyte', 'get_solution_revision',
    // Atomic deletes and the legacy solution delete, which now runs in one transaction
    'delete_atomic_core', 'delete_solution_atomic', 'delete_buffer_atomic', 'delete_analyte_atomic', 'delete_model_atomic', 'delete_noise_atomic', 'delete_project_atomic', 'delete_atomic_capabilities',
    'delete_solution', 'lock_solution_constituents',
    // Atomic buffer save
    'buffer_save_core', 'save_buffer', 'save_buffer_in_import', 'buffer_save_capabilities', 'get_buffer_revision',
    // Atomic analyte save
    'analyte_save_core', 'save_analyte', 'save_analyte_in_import', 'analyte_save_capabilities', 'get_analyte_revision',
    // Atomic project save and the delete that shares its lock
    'project_save_core', 'save_project', 'save_project_in_import', 'project_save_capabilities', 'get_project_revision',
    'get_project_experiments', 'delete_project',
    // Atomic model and noise save and the deletes that share their locks
    'model_save_core', 'save_model', 'save_noise', 'model_save_capabilities', 'get_model_revision', 'get_noise_revision',
    // Atomic run protocol save and the deletes of a protocol and an analysis profile
    'pw_is_str', 'pw_is_int', 'pw_is_float', 'run_protocol_save_core', 'save_run_protocol', 'run_protocol_delete_core',
    'delete_protocol_atomic', 'delete_aprofile_atomic', 'protocol_write_capabilities', 'get_protocol_revision', 'get_aprofile_revision',
    // Sign-in session tokens and the person edit that verifies before comparing
    'update_person', 'check_user_password', 'confirm_password', 'create_session', 'create_session_for',
    'end_session', 'renew_session',
    // Atomic investigator save
    'investigator_save_core', 'save_investigator', 'save_investigator_in_import', 'get_investigator',
    'investigator_save_capabilities', 'verify_person_edit_permission', 'new_person',
    // Replace of a run's data inside the importer's transaction
    'replace_run_data_in_import', 'import_run_capabilities', 'get_run_revision',
    // Time zone support check that does not read mysql.time_zone_name
    'timestamp2UTC',
    // Schema fixes
    'release_run_reservations', 'new_experiment', 'update_experiment', 'delete_experiment', 'clear_data_for_experiment',
    'new_aprofile', 'create_buffer_component', 'update_autoflow_report_at_import_for_run', 'get_report_info_by_id_for_run',
    // Procedure fixes
    'check_user', 'check_user_email', 'delete_aprofile', 'new_cell_experiment', 'new_speedstep', 'delete_run_pcsa_recs',
    'clear_autoflowGMPReportRecord', 'clear_referenceScanRecord', 'set_person_grev_status', 'unset_person_grev_status',
    'set_person_gappr_status', 'unset_person_gappr_status', 'update_autoflow_with_gmpReviewID',
    'update_autoflow_with_statusID', 'new_autoflow_analysis_stages_record', 'update_autoflow_runid_starttime',
    'autoflow_liveupdate_status_revert', 'autoflow_import_status_revert', 'autoflow_edit_status_revert',
    'autoflow_esigning_status_revert', 'autoflow_stages_revert', 'fitmen_autoflow_analysis_status_revert',
    'autoflow_abde_analysis_status_revert', 'autoflow_velmwl_analysis_status_revert', 'new_gmp_review_history_record',
    'upload_referenceScanData', 'upload_gmpReportData', 'upload_gmpReportData_html', 'upload_gmpReportEsignData',
    'new_timestate', 'update_editedData', 'delete_eprofile', 'new_solutionBuffer', 'set_autoflow_auto_increment',
    'delete_report_rows', 'delete_report', 'delete_rawData', 'delete_editedData', 'expdel_core', 'delete_rawData_record',
    'delete_editedData_checked', 'data_delete_capabilities', 'update_instrument_select_by_id',
    'verify_owner_permission', 'new_report', 'new_project2', 'new_protocol',
    'new_gmp_review_record', 'update_gmp_review_record_by_admin', 'update_gmp_review_record_by_esigner',
    'update_person', 'new_person', 'us3_people_authorize', 'us3_session_expiry', 'us3_is_authority_refusal', 'us3_web_session_start', 'us3_people_audit', 'account_update', 'account_create', 'account_delete', 'account_register', 'account_activate', 'account_session_open', 'account_session_open_pam', 'account_session_close', 'account_set_password', 'account_reset_password', 'us3_session_actor',
    // Access administration
    'claim_clock_utc', 'us3_utc_now', 'us3_access_valid', 'us3_effective_level', 'us3_policy_allows', 'us3_access_audit', 'access_entitlement_status', 'access_entitlement_publish', 'us3_access_group_manager', 'access_group_create', 'access_group_update', 'access_group_delete', 'access_group_member_add', 'access_group_member_remove', 'access_group_list', 'access_group_members', 'access_person_roles', 'access_policy_publish', 'access_policy_effective', 'us3_owns_protocol', 'access_can_run_shared', 'access_run_grant_create', 'access_run_grant_revoke', 'access_delegation_create', 'access_delegation_revoke', 'access_delegation_active', 'us3_component_owner', 'access_can_reuse', 'access_component_grant_create', 'access_component_grant_revoke', 'access_shares_list', 'access_audit_list', 'access_run_accept', 'get_accepted_run_input', 'us3_protocol_disclosure_ok', 'access_run_import_open', 'access_run_import', 'us3_reuse_granted', 'get_shared_protocol_desc', 'verify_protocol_read', 'get_protocol_info', 'new_solutionAnalyte', 'verify_experiment_write_permission', 'verify_editData_write_permission', 'new_experiment_solution', 'new_rawData', 'upload_aucData', 'new_editedData', 'upload_editData', 'update_timestate', 'upload_timestate',
    // Instruments, labs and reference data: audited writers, delete guards and the lab procedures
    'us3_hardware_audit', 'us3_hardware_dependents', 'us3_lab_manager', 'lab_create', 'lab_update', 'lab_delete',
    'add_rotor', 'add_rotor_calibration', 'replace_rotor_calibration', 'delete_rotor_calibration', 'delete_rotor', 'add_lab',
    'add_instrument', 'add_instrument_new', 'update_instrument', 'update_instrument_new', 'update_instrument_set_selected',
    'update_instrument_set_unselected', 'delete_instrument', 'decode_instrument_passw', 'add_radialcal', 'new_referenceScanRecord',
    // GMP e-signature authority and atomic operations
    'delete_gmp_review_record_by_id', 'gmp_esign_head_id', 'gmp_esign_has_signed', 'gmp_esign_is_run_manager',
    'gmp_esign_may_archive', 'gmp_review_capabilities', 'get_gmp_review_revision', 'sign_gmp_review_record',
    'archive_gmp_review_record',
    // Permission checks that take the caller from p_personGUID, which this branch builds on
    'delete_person', 'verify_analyte_permission', 'verify_buffer_permission', 'verify_experiment_permission',
    'verify_model_permission', 'verify_mrecs_permission', 'verify_noise_permission', 'verify_project_permission',
    'verify_protocol_permission', 'verify_report_permission', 'verify_solution_permission',
    // HPC and dispatch
    'us3_person_authority', 'dispatch_person_authority', 'us3_job_participant', 'job_cancel_decision', 'job_view_scope', 'job_submit_authorize', 'account_effective_level', 'delete_HPCRequest',
    // Host operations (account_update and account_create are listed above)
    'us3_pam_name_ok', 'us3_host_actor', 'host_sql_audit', 'host_stats_audit', 'host_pam_audit',
    // Experiment import and analysis records
    'delete_impact_capabilities', 'us3_experiment_bound', 'us3_edit_experiment', 'us3_model_experiment', 'us3_noise_experiment', 'us3_mrecs_experiment', 'us3_bound_write_ok', 'verify_experiment_delete_permission', 'verify_editData_delete_permission', 'verify_model_delete_permission', 'verify_noise_delete_permission', 'verify_mrecs_delete_permission', 'us3_experiment_derived', 'us3_experiment_derived_count', 'experiment_delete_impact', 'us3_experiment_delete_audit', 'access_run_discard', 'access_sentinel_check', 'verify_editData_permission', 'clear_data_for_experiment_old', 'delete_cell_experiments', 'delete_speedsteps', 'delete_experiment_solutions', 'delete_timestate', 'delete_editedData', 'delete_model', 'delete_noise', 'delete_mrecs', 'new_model', 'update_model', 'new_noise', 'update_noise', 'new_mrecs', 'update_mrecs', 'count_aprofiles', 'get_aprofile_desc', 'get_aprofile_info', 'get_aprofile_info_byID',
    // Reporting and export
    'us3_report_owner_readable', 'us3_report_readable', 'report_read_authorize', 'report_read_authorize_triple', 'report_read_authorize_document', 'report_picker_owners', 'report_list', 'export_authorize', 'export_audit',
    // Reads that check the caller
    'get_editedDataFilenamesIDs', 'get_noiseTypesIDs',
    // Optima acquisition plugin operations, leases, bindings, observations and publication
    'optima_uuid_ok', 'optima_import_identity', 'optima_actor_problem', 'optima_lease_held', 'optima_result',
    'optima_operation_record', 'optima_operation_claim', 'optima_operation_lease', 'optima_operation_recover',
    'optima_operation_dispatch', 'optima_command_outcome', 'optima_operation_finish', 'optima_operation_reconcile',
    'optima_run_bind', 'optima_observation_record', 'optima_artifact_publish', 'optima_capabilities',
    'optima_command_in_flight', 'optima_is_service', 'optima_operation_visible', 'optima_operation_row',
    'optima_operation_get', 'optima_command_current', 'optima_command_audit', 'optima_handoff_block', 'optima_artifact_get',
    'optima_artifact_chunk_put', 'optima_import_check', 'optima_artifact_files', 'optima_artifact_file_read',
    'optima_handoff_max_attempts', 'optima_handoff_exhaust', 'optima_handoff_pending', 'optima_handoff_context',
    'optima_operation_acknowledge',
    'optima_submit_actor', 'optima_submit_experiment', 'optima_submit_protocol', 'optima_reviewed_input_get',
    'optima_operation_queue', 'optima_submission_checkpoint', 'optima_run_bindings',
    'optima_run_create', 'optima_submission_bindings', 'optima_run_bind_select', 'optima_details_mismatch', 'optima_detail_differs', 'optima_submit_accept_run', 'save_gmp_run_core', 'access_run_accept_core',
  );
}

function routine_definitions( $schema )
{
  $root = connect( 'root' );
  $defs = array();
  foreach ( q( $root, "SELECT type AS ROUTINE_TYPE, name AS ROUTINE_NAME, body_utf8 AS ROUTINE_DEFINITION, CONVERT( param_list USING utf8 ) AS PARAM_LIST, CONVERT( returns USING utf8 ) AS RETURNS
                       FROM mysql.proc WHERE db = '$schema'" ) as $r )
    $defs[ $r['ROUTINE_NAME'] ] = $r['ROUTINE_TYPE'] . "\n" . $r['PARAM_LIST'] . "\n" . $r['RETURNS'] . "\n" . $r['ROUTINE_DEFINITION'];
  return $defs;
}

function test_routines_not_listed_are_unchanged()
{
  $base = env( 'US3_TEST_BASE_SQL_DIR', '' );
  if ( $base === '' )
  {
    echo "     (skipped: US3_TEST_BASE_SQL_DIR not set)\n";
    return;
  }
  $name = cfg( 'db' ) . '_base';
  load_instance( $name, null, $base );
  $old = routine_definitions( $name );
  $new = routine_definitions( cfg( 'db' ) );
  connect( 'root' )->query( "DROP DATABASE `$name`" );

  $listed  = array_flip( changed_routines() );
  $changed = array();
  foreach ( $old as $n => $d )
    if ( ! isset( $listed[ $n ] ) && ( ! isset( $new[ $n ] ) || $new[ $n ] !== $d ) )
      $changed[] = $n;
  foreach ( $new as $n => $d )
    if ( ! isset( $listed[ $n ] ) && ! isset( $old[ $n ] ) )
      $changed[] = "$n (new)";
  assert_eq( array(), $changed, 'routines changed but not listed' );
}
