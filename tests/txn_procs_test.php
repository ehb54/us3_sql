<?php
// Procedures for use inside a caller's transaction.

// Routines that may run inside a coordinated transaction.
// Routine bodies, read as root because information_schema hides them from other logins.
function routine_bodies( $where )
{
  $db = connect( 'root' );
  $rows = q( $db, "SELECT ROUTINE_NAME, ROUTINE_DEFINITION FROM information_schema.ROUTINES
                   WHERE ROUTINE_SCHEMA = '" . cfg( 'db' ) . "' AND ( $where )" );
  $bodies = array();
  foreach ( $rows as $r )
    $bodies[ $r['ROUTINE_NAME'] ] = preg_replace( '/--[^\n]*/', '', (string) $r['ROUTINE_DEFINITION'] );
  return $bodies;
}

// The statements a routine on a coordinated allowlist must not contain.
function transaction_breaking_patterns()
{
  return array( '/\bSTART\s+TRANSACTION\b/i', '/\bBEGIN\s+WORK\b/i', '/\bCOMMIT\b/i', '/\bROLLBACK\b/i',
                '/\bDECLARE\s+\w+\s+HANDLER\b/i', '/\bFOREIGN_KEY_CHECKS\b/i',
                '/\b(ALTER|CREATE|DROP|TRUNCATE|RENAME)\s+(TABLE|INDEX|SEQUENCE)\b/i' );
}

function breaking_matches( $body )
{
  $found = array();
  foreach ( transaction_breaking_patterns() as $p )
    if ( preg_match( $p, $body ) )
      $found[] = $p;
  return $found;
}

function test_in_transaction_routines_hold_no_transaction_statements()
{
  $bodies = routine_bodies( "ROUTINE_NAME LIKE 'claim\\_%' OR ROUTINE_NAME LIKE '%\\_from'
                             OR ROUTINE_NAME LIKE '%\\_in\\_txn'
                             OR ROUTINE_NAME IN ( 'autoflow_status_expect', 'velmwl_row_for_update' )" );
  assert_true( count( $bodies ) >= 25, 'found the in-transaction routines: ' . count( $bodies ) );
  foreach ( $bodies as $name => $body )
  {
    assert_true( strlen( $body ) > 20, "$name body readable" );
    assert_eq( array(), breaking_matches( $body ), $name );
  }

  // The check finds what it looks for
  $old = routine_bodies( "ROUTINE_NAME IN ( 'autoflow_import_status', 'autoflow_esigning_status', 'set_autoflow_auto_increment' )" );
  foreach ( $old as $name => $body )
    assert_true( count( breaking_matches( $body ) ) > 0, "control $name is caught" );
  assert_eq( 3, count( $old ), 'controls found' );
}

function run_status( $run )
{
  return q1( connect( 'app' ), "SELECT status FROM autoflow WHERE ID = $run" );
}

function test_status_changes_only_from_the_expected_status()
{
  $db = connect();
  list( $run ) = new_run();

  $r = call_proc( $db, 'update_autoflow_at_live_update_from', 'analyst', array( $run, '/data/x', 'LIVE_UPDATE' ) )[0][0];
  assert_eq( config_code( 'OK' ), (int) $r['status'], 'live update from LIVE_UPDATE' );
  assert_eq( 'EDITING', run_status( $run ), 'moved to EDITING' );

  // A stale session that still thinks the run is at LIVE_UPDATE is refused
  $r = call_proc( $db, 'update_autoflow_at_live_update_from', 'analyst', array( $run, '/data/y', 'LIVE_UPDATE' ) )[0][0];
  assert_eq( config_code( 'STATUS_CHANGED' ), (int) $r['status'], 'stale live update' );
  assert_eq( 'EDITING', $r['currentStatus'], 'reports the current status' );
  assert_eq( '/data/x', q1( $db, "SELECT dataPath FROM autoflow WHERE ID = $run" ), 'nothing changed' );

  $steps = array(
    array( 'update_autoflow_at_lims_import_from', array( 'f.auc', 1, 1, $run, 'EDITING' ), 'EDIT_DATA' ),
    array( 'update_autoflow_at_edit_data_from',   array( '1,2', $run, 'EDIT_DATA' ),       'ANALYSIS' ),
    array( 'update_autoflow_at_analysis_from',    array( $run, 'ANALYSIS' ),               'REPORT' ),
    array( 'update_autoflow_at_report_from',      array( $run, 'REPORT' ),                 'E-SIGNATURES' ),
    array( 'update_autoflow_at_reset_live_update_from', array( $run, 'E-SIGNATURES' ),     'LIVE_UPDATE' ),
  );
  foreach ( $steps as $s )
  {
    // Starting a run that has not failed over is for an administrator
    $who = $s[0] === 'update_autoflow_at_reset_live_update_from' ? 'admin' : 'analyst';
    $r = call_proc( $db, $s[0], $who, $s[1] )[0][0];
    assert_eq( config_code( 'OK' ), (int) $r['status'], $s[0] );
    assert_eq( $s[2], run_status( $run ), "{$s[0]} result" );
  }

  // Analysis to REPORT, attempted by every polling session: only the first moves it
  connect( 'app' )->query( "UPDATE autoflow SET status = 'ANALYSIS' WHERE ID = $run" );
  assert_eq( config_code( 'OK' ), (int) call_proc( $db, 'update_autoflow_at_analysis_from', 'analyst', array( $run, 'ANALYSIS' ) )[0][0]['status'], 'first poller' );
  assert_eq( config_code( 'STATUS_CHANGED' ), (int) call_proc( $db, 'update_autoflow_at_analysis_from', 'analyst2', array( $run, 'ANALYSIS' ) )[0][0]['status'], 'second poller' );

  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), (int) call_proc( $db, 'update_autoflow_at_report_from', 'analyst', array( 999999, 'REPORT' ) )[0][0]['status'], 'missing run' );
}

function test_status_change_waits_for_the_run_row_lock()
{
  list( $run ) = new_run();
  $a = connect();
  $b = connect();
  $b->query( 'SET SESSION innodb_lock_wait_timeout = 1' );
  $a->query( 'START TRANSACTION' );
  call_proc( $a, 'update_autoflow_at_live_update_from', 'analyst', array( $run, '/a', 'LIVE_UPDATE' ) );
  $waited = false;
  try
  {
    call_proc( $b, 'update_autoflow_at_live_update_from', 'analyst2', array( $run, '/b', 'LIVE_UPDATE' ) );
  }
  catch ( mysqli_sql_exception $e )
  {
    $waited = ( $e->getCode() === 1205 );
  }
  assert_true( $waited, 'the second change waits on the first one\'s lock' );
  $a->query( 'ROLLBACK' );
  assert_eq( 'LIVE_UPDATE', run_status( $run ), 'rolled back' );
}

function test_velmwl_channel_procedures_inside_a_rolled_back_transaction_leave_nothing()
{
  $db = connect();
  list( $run ) = new_run();
  $before = q1( $db, "SELECT COUNT(*) FROM autoflowAnalysisVelMwl WHERE autoflowID = $run" );

  $db->query( 'START TRANSACTION' );
  $sets = call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_decision_in_txn', 'analyst',
                     array( $run, '1A', 'Accepted', 2, 'Analyst', 'f1' ) );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], 'decision' );
  assert_eq( 1, (int) $sets[1][0]['newly_recorded'], 'newly recorded' );
  assert_eq( 'Accepted', $sets[1][0]['recorded_decision'], 'recorded decision' );
  call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_filename_in_txn', 'analyst', array( $run, '1A', 'f2' ) );
  call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_2dsaModel_in_txn', 'analyst', array( $run, '1A', 's1', uuid() ) );
  call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_prepDone_in_txn', 'analyst', array( $run, '1A' ) );
  assert_eq( 1, q1( $db, 'SELECT @@in_transaction' ), 'still inside the caller transaction' );
  $db->query( 'ROLLBACK' );

  assert_eq( $before, q1( $db, "SELECT COUNT(*) FROM autoflowAnalysisVelMwl WHERE autoflowID = $run" ), 'no row left' );
}

function test_velmwl_channel_decision_first_writer_wins()
{
  $db = connect();
  list( $run ) = new_run();
  call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_decision_in_txn', 'analyst', array( $run, '2B', 'Accepted', 2, 'A', 'fa' ) );
  $sets = call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_decision_in_txn', 'analyst2', array( $run, '2B', 'Rejected', 3, 'B', 'fb' ) );
  assert_eq( 0, (int) $sets[1][0]['newly_recorded'], 'second decision not recorded' );
  assert_eq( 'Accepted', $sets[1][0]['recorded_decision'], 'first decision kept' );

  call_proc( $db, 'reset_autoflowAnalysisVelMwl_channel_incomplete_in_txn', 'analyst', array( $run, '2B' ) );
  $sets = call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_decision_in_txn', 'analyst2', array( $run, '2B', 'Rejected', 3, 'B', 'fb' ) );
  assert_eq( 1, (int) $sets[1][0]['newly_recorded'], 'an incomplete Accepted channel is reset and decided again' );
}

function test_velmwl_channel_decision_stores_the_person_as_a_number()
{
  $db = connect();
  list( $run ) = new_run();
  call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_decision', 'analyst', array( $run, '1A', 'Rejected', 2, 'A', 'fa' ) );
  call_proc( $db, 'update_autoflowAnalysisVelMwl_channel_decision_in_txn', 'analyst', array( $run, '2B', 'Rejected', 2, 'A', 'fb' ) );
  $d = json_decode( q1( connect( 'app' ), "SELECT channelDecisions FROM autoflowAnalysisVelMwl WHERE autoflowID = $run" ), true );
  foreach ( array( '1A', '2B' ) as $ch )
    assert_true( 2 === $d[ $ch ]['decisionByID'], "$ch decisionByID is a JSON number: " . json_encode( $d ) );
}
