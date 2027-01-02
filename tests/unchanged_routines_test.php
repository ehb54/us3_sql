<?php
// Every routine this change does not list is byte-identical to the SQL it started from.

// Routines this change adds or changes on purpose.
function changed_routines()
{
  return array(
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
    // The legacy VEL-MWL writer also stores decisionByID as a JSON number.
    'update_autoflowAnalysisVelMwl_channel_decision',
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
    'get_experiment_info_by_runID', 'release_run_reservations', 'new_experiment', 'update_experiment', 'delete_experiment', 'clear_data_for_experiment',
    'new_aprofile', 'create_buffer_component', 'update_autoflow_report_at_import_for_run', 'get_report_info_by_id_for_run',
    // Append audit events against the current row even in an older transaction.
    'update_autoflowStatusAnalysisFitmen_record', 'update_autoflowStatusAnalysisCancel_record',
    'update_autoflowStatusAnalysisFitmen_record_old',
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
    // GMP e-signature authority and atomic operations
    'delete_gmp_review_record_by_id', 'gmp_esign_head_id', 'gmp_esign_has_signed', 'gmp_esign_is_run_manager',
    'gmp_esign_may_archive', 'gmp_review_capabilities', 'get_gmp_review_revision', 'sign_gmp_review_record',
    'archive_gmp_review_record',
    // GMP e-signature authority and atomic operations
    'delete_gmp_review_record_by_id', 'gmp_esign_head_id', 'gmp_esign_has_signed', 'gmp_esign_is_run_manager',
    'gmp_esign_may_archive', 'gmp_review_capabilities', 'get_gmp_review_revision', 'sign_gmp_review_record',
    'archive_gmp_review_record',
    // Permission checks that take the caller from p_personGUID, which this branch builds on
    'delete_person', 'verify_analyte_permission', 'verify_buffer_permission', 'verify_experiment_permission',
    'verify_model_permission', 'verify_mrecs_permission', 'verify_noise_permission', 'verify_project_permission',
    'verify_protocol_permission', 'verify_report_permission', 'verify_solution_permission',
    // Reads that check the caller
    'get_editedDataFilenamesIDs', 'get_noiseTypesIDs',
    'get_aprofile_desc', 'get_aprofile_info', 'get_aprofile_info_byID',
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
