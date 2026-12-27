<?php
require_once __DIR__ . '/save_lib.php';
// Atomic deletes of experiment data. Run: php tests/run.php test_dd_
// Uses its own database (tests/fixtures/delete_hooks.sql); assertions on stored state read through a SELECT-only login.

function dd_name( $base = false )
{
  return cfg( 'db' ) . ( $base ? '_ddb' : '_dd' );
}

function dd_logins()
{
  return array( 'app'     => array( 'us3t_dd_app',     'dd-app-pw' ),
                'reader'  => array( 'us3t_dd_reader',  'dd-reader-pw' ),
                'fixture' => array( 'us3t_dd_fixture', 'dd-fixture-pw' ) );
}

function dd_allowlist()
{
  return array( 'delete_experiment', 'clear_data_for_experiment', 'delete_rawData', 'delete_editedData',
                'delete_rawData_record', 'delete_editedData_checked', 'data_delete_capabilities', 'check_run_data_clear' );
}

function dd_connect( $who = 'app', $base = false )
{
  list( $u, $p ) = dd_logins()[ $who ];
  $db = new mysqli( cfg( 'host' ), $u, $p, dd_name( $base ), cfg( 'port' ) );
  $db->set_charset( 'utf8mb4' );
  return $db;
}

function dd_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
  );
}

function dd_boot( $base = false )
{
  static $booted = array();
  $key = $base ? 'base' : 'new';
  if ( isset( $booted[ $key ] ) )
    return;
  $booted[ $key ] = true;
  $name = dd_name( $base );
  $dir  = $base ? env( 'US3_TEST_ORACLE_SQL_DIR', '' ) : null;
  load_instance( $name, null, $dir );
  mysql_cli( $name, __DIR__ . '/fixtures/delete_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  foreach ( dd_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
  foreach ( dd_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . dd_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . dd_logins()['fixture'][0] . "'@'%'" );
  foreach ( dd_allowlist() as $routine )
    if ( $root->query( "SELECT 1 FROM mysql.proc WHERE db = '$name' AND name = '$routine'" )->num_rows > 0 )
      $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . dd_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () use ( $name ) {
    $root = connect( 'root' );
    $root->query( "DROP DATABASE IF EXISTS `$name`" );
    foreach ( dd_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function dd_ins( $f, $sql )
{
  $f->query( $sql );
}

// Resets the data to the seed: runs E10 (Alice, a full set), E20 (Carol), E30, E40 and E41 (named by autoflow rows),
// E50 (rotor calibration) and E60 (autoflow history).
function dd_seed( $base = false )
{
  dd_boot( $base );
  $f = dd_connect( 'fixture', $base );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'documentLink', 'reportDocument', 'reportTriple', 'reportPerson', 'report', 'pcsa_modelrecs', 'noise', 'modelPerson',
                   'model', 'editedData', 'rawData', 'speedstep', 'timestate', 'experimentPerson', 'experimentRunReservation',
                   'experiment', 'autoflow', 'autoflowHistory', 'autoflowModelsLink', 'rotorCalibration', 'dd_obs', 'dd_fail',
                   'authPasswordFailure' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'DELETE FROM editedData WHERE editedDataID <> 1' );
  $f->query( "INSERT IGNORE INTO editedData SET editedDataID = 1, rawDataID = NULL, editGUID = '00000000-0000-0000-0000-000000000000',
                                                label = 'UNASSIGNED', data = '', comment = 'placeholder'" );

  $exps = array( 10 => array( 'RUNA', 2 ), 20 => array( 'RUNB', 3 ), 30 => array( 'RUNG', 2 ), 40 => array( 'RUNM', 2 ),
                 41 => array( 'RUNN', 2 ), 50 => array( 'RUNC', 2 ), 60 => array( 'RUNH', 2 ) );
  foreach ( $exps as $id => $e )
  {
    dd_ins( $f, "INSERT INTO experiment ( experimentID, runID, instrumentID, dateBegin ) VALUES ( $id, '{$e[0]}', 1, '2026-01-01' )" );
    dd_ins( $f, "INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( $id, {$e[1]} )" );
    dd_ins( $f, "INSERT INTO experimentRunReservation ( personID, runID ) VALUES ( {$e[1]}, '{$e[0]}' )" );
  }
  // raw => experiment; edit => raw; model => edit
  $raws   = array( 101 => 10, 102 => 10, 111 => 20, 121 => 30, 131 => 40, 141 => 41, 151 => 50, 161 => 60 );
  $edits  = array( 201 => 101, 202 => 101, 203 => 102, 211 => 111, 221 => 121, 231 => 131, 241 => 141, 251 => 151, 261 => 161 );
  $models = array( 301 => 201, 302 => 203, 311 => 211, 321 => 221, 331 => 231, 341 => 241 );
  foreach ( $raws as $id => $exp )
    dd_ins( $f, "INSERT INTO rawData ( rawDataID, rawDataGUID, experimentID, solutionID, channelID ) VALUES ( $id, UUID(), $exp, 1, 1 )" );
  foreach ( $edits as $id => $raw )
    dd_ins( $f, "INSERT INTO editedData ( editedDataID, rawDataID, editGUID ) VALUES ( $id, $raw, UUID() )" );
  foreach ( $models as $id => $edit )
  {
    dd_ins( $f, "INSERT INTO model ( modelID, editedDataID, modelGUID ) VALUES ( $id, $edit, UUID() )" );
    dd_ins( $f, "INSERT INTO modelPerson ( modelID, personID ) VALUES ( $id, 2 )" );
  }
  dd_ins( $f, "INSERT INTO noise ( noiseID, noiseGUID, editedDataID, modelID ) VALUES ( 401, UUID(), 201, 301 )" );
  dd_ins( $f, "INSERT INTO report ( reportID, reportGUID, experimentID, runID ) VALUES ( 501, UUID(), 10, 'RUNA' )" );
  dd_ins( $f, "INSERT INTO reportTriple ( reportTripleID, reportTripleGUID, reportID ) VALUES ( 601, UUID(), 501 )" );
  dd_ins( $f, "INSERT INTO reportDocument ( reportDocumentID, reportDocumentGUID, editedDataID ) VALUES ( 701, UUID(), 201 )" );
  dd_ins( $f, "INSERT INTO documentLink ( documentLinkID, reportTripleID, reportDocumentID ) VALUES ( 801, 601, 701 )" );
  dd_ins( $f, "INSERT INTO speedstep ( experimentID, scans, durationhrs, durationmins, delayhrs, delaymins, rotorspeed, acceleration,
                                       w2tfirst, w2tlast, timefirst, timelast, setspeed, avgspeed, speedsdev )
               VALUES ( 10, 1, 1, 0, 0, 0, 1000, 100, 0, 0, 0, 0, 1000, 1000, 0 )" );
  dd_ins( $f, "INSERT INTO timestate ( experimentID, filename ) VALUES ( 10, 'ts.xml' )" );
  dd_ins( $f, "INSERT INTO autoflow ( ID, filename, runName ) VALUES ( 1, 'RUNG-extra', 'g' )" );
  dd_ins( $f, "INSERT INTO autoflowHistory ( ID, filename ) VALUES ( 1, 'RUNH' )" );
  dd_ins( $f, "INSERT INTO autoflowModelsLink ( autoflowAnalysisID, modelsDesc, autoflowID )
               VALUES ( 1, '{\"2DSA_IT\":[{\"modelID\":\"331\"}]}', 1 ), ( 2, '{\"2DSA\":[{\"modelID\":\"341\"}]}', 2 )" );
  dd_ins( $f, "INSERT INTO rotorCalibration ( rotorCalibrationID, rotorCalibrationGUID, label, calibrationExperimentID )
               VALUES ( 1, UUID(), 'cal', 50 )" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->close();
}

function dd_args( $db, $who, $args )
{
  $p   = dd_people()[ $who ];
  $all = array_merge( array( $p[0], $who === 'badpw' ? 'wrong' : $p[1] ), $args );
  return implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) );
}

function dd_sql( $db, $proc, $who, $args = array() )
{
  return "CALL $proc(" . dd_args( $db, $who === 'badpw' ? 'alice' : $who, $args ) . ')' ;
}

// Calls a delete and returns its status; an error from the database is returned as 'E' . code
function dd_call( $db, $proc, $who, $args )
{
  $p   = dd_people()[ $who === 'badpw' ? 'alice' : $who ];
  $pw  = $who === 'badpw' ? 'wrong' : $p[1];
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                  array_merge( array( $p[0], $pw ), $args ) ) ) . ')';
  try
  {
    $sets = multi( $db, $sql );
  }
  catch ( mysqli_sql_exception $e )
  {
    return 'E' . $e->getCode();
  }
  return (int) $sets[ count( $sets ) - 1 ][0]['status'];
}

function dd_state( $base = false )
{
  $reader = dd_connect( 'reader', $base );
  $reader->query( 'COMMIT' );
  $out = array();
  foreach ( array(
    'experiment'     => 'SELECT experimentID FROM experiment ORDER BY 1',
    'experimentPerson' => 'SELECT experimentID, personID FROM experimentPerson ORDER BY 1, 2',
    'reservation'    => 'SELECT personID, runID FROM experimentRunReservation ORDER BY 1, 2',
    'speedstep'      => 'SELECT speedstepID, experimentID FROM speedstep ORDER BY 1',
    'timestate'      => 'SELECT timestateID, experimentID FROM timestate ORDER BY 1',
    'rawData'        => 'SELECT rawDataID, experimentID FROM rawData ORDER BY 1',
    'editedData'     => 'SELECT editedDataID, rawDataID FROM editedData ORDER BY 1',
    'model'          => 'SELECT modelID, editedDataID FROM model ORDER BY 1',
    'modelPerson'    => 'SELECT modelID, personID FROM modelPerson ORDER BY 1',
    'noise'          => 'SELECT noiseID, modelID FROM noise ORDER BY 1',
    'pcsa'           => 'SELECT mrecsID, editedDataID FROM pcsa_modelrecs ORDER BY 1',
    'report'         => 'SELECT reportID, experimentID FROM report ORDER BY 1',
    'reportTriple'   => 'SELECT reportTripleID FROM reportTriple ORDER BY 1',
    'reportDocument' => 'SELECT reportDocumentID, editedDataID FROM reportDocument ORDER BY 1',
    'documentLink'   => 'SELECT documentLinkID FROM documentLink ORDER BY 1',
  ) as $k => $sql )
    $out[ $k ] = q( $reader, $sql );
  $reader->close();
  return $out;
}

function dd_count( $sql, $base = false )
{
  $reader = dd_connect( 'reader', $base );
  $reader->query( 'COMMIT' );
  $n = (int) q1( $reader, $sql );
  $reader->close();
  return $n;
}

function dd_arm( $tbl, $n, $action = 'signal', $sleep = 0, $base = false )
{
  $f = dd_connect( 'fixture', $base );
  $f->query( "INSERT INTO dd_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function dd_disarm( $base = false )
{
  $f = dd_connect( 'fixture', $base );
  $f->query( 'DELETE FROM dd_fail' );
  $f->close();
}

function dd_obs( $base = false )
{
  $reader = dd_connect( 'reader', $base );
  $rows   = array_column( q( $reader, 'SELECT tbl FROM dd_obs ORDER BY seq' ), 'tbl' );
  $reader->close();
  return $rows;
}

function dd_version( $table, $col, $id )
{
  return dd_count( "SELECT rowVersion FROM $table WHERE $col = $id" );
}

// What each legacy delete is called with for the seeded experiment E10 and edit 201
function dd_legacy_calls()
{
  return array( 'delete_experiment' => 10, 'clear_data_for_experiment' => 10, 'delete_rawData' => 10, 'delete_editedData' => 201 );
}

// The legacy names keep their outcomes and permissions, as the base procedures give them

function test_dd_legacy_deletes_remove_what_they_always_removed()
{
  dd_seed();
  $db = dd_connect();
  assert_eq( 0, dd_call( $db, 'delete_experiment', 'alice', array( 10 ) ), 'delete_experiment status' );
  $s = dd_state();
  assert_eq( array( 20, 30, 40, 41, 50, 60 ), array_map( 'intval', array_column( $s['experiment'], 'experimentID' ) ), 'experiments left' );
  foreach ( array( 'speedstep', 'timestate', 'report', 'reportTriple', 'reportDocument', 'documentLink', 'noise' ) as $t )
    assert_eq( array(), $s[ $t ], "$t of E10 gone" );
  assert_eq( array( 111, 121, 131, 141, 151, 161 ), array_map( 'intval', array_column( $s['rawData'], 'rawDataID' ) ), 'other raw data stays' );
  assert_eq( 0, dd_count( "SELECT COUNT(*) FROM experimentRunReservation WHERE runID = 'RUNA'" ), 'reservation released' );
  assert_eq( 1, dd_count( 'SELECT COUNT(*) FROM editedData WHERE editedDataID = 1' ), 'placeholder edit stays' );
}

function test_dd_permissions_and_outcomes_match_the_old_procedures()
{
  if ( env( 'US3_TEST_ORACLE_SQL_DIR', '' ) === '' )
  {
    echo "     (skipped: US3_TEST_ORACLE_SQL_DIR not set)\n";
    return;
  }
  $cases = 0;
  foreach ( dd_legacy_calls() as $proc => $id )
    foreach ( array( 'alice', 'carol', 'admin', 'zero', 'badpw', 'missing' ) as $who )
    {
      $target = $who === 'missing' ? 9999 : $id;
      $caller = $who === 'missing' ? 'alice' : $who;
      $result = array();
      foreach ( array( false, true ) as $base )
      {
        dd_seed( $base );
        $db = dd_connect( 'app', $base );
        if ( $base )
          $db = dd_connect( 'fixture', true );
        $result[ $base ? 'old' : 'new' ] = array( dd_call( $db, $proc, $caller, array( $target ) ), dd_state( $base ) );
        $db->close();
      }
      assert_eq( $result['old'][0], $result['new'][0], "$proc as $who: status" );
      assert_eq( $result['old'][1], $result['new'][1], "$proc as $who: resulting data" );
      $cases++;
    }
  assert_eq( 24, $cases, 'cases compared' );
}

// Atomic: a failure anywhere leaves everything intact

function dd_failure_cases()
{
  // procedure, id, tables whose delete can be made to fail
  return array(
    array( 'delete_experiment',          10,  array( 'noise', 'model', 'reportDocument', 'documentLink', 'reportTriple', 'report',
                                                     'editedData', 'rawData', 'experimentPerson', 'speedstep', 'timestate', 'experiment' ) ),
    array( 'clear_data_for_experiment',  10,  array( 'noise', 'model', 'report', 'editedData', 'rawData', 'experiment' ) ),
    array( 'delete_rawData',             10,  array( 'noise', 'model', 'report', 'editedData', 'rawData' ) ),
    array( 'delete_editedData',          201, array( 'reportDocument', 'model', 'noise', 'editedData' ) ),
    array( 'delete_rawData_record',      101, array( 'reportDocument', 'model', 'noise', 'editedData', 'rawData' ) ),
    array( 'delete_editedData_checked',  201, array( 'reportDocument', 'model', 'noise', 'editedData' ) ),
  );
}

function dd_extra( $proc )
{
  return in_array( $proc, array( 'delete_rawData_record', 'delete_editedData_checked' ) ) ? array( null ) : array();
}

function test_dd_a1_a_failure_at_any_table_leaves_everything_intact()
{
  $n = 0;
  foreach ( dd_failure_cases() as $case )
  {
    list( $proc, $id, $tables ) = $case;
    foreach ( $tables as $t )
    {
      dd_seed();
      $before = dd_state();
      dd_arm( $t, 1 );
      $db     = dd_connect();
      $status = dd_call( $db, $proc, 'alice', array_merge( array( $id ), dd_extra( $proc ) ) );
      dd_disarm();
      assert_true( is_string( $status ) && $status[0] === 'E', "$proc with a failure on $t returns a database error, got " . var_export( $status, true ) );
      assert_eq( $before, dd_state(), "$proc with a failure on $t leaves the data unchanged" );
      assert_true( in_array( $t, dd_obs() ), "$proc reached the delete on $t" );
      // The connection is usable and the same call now succeeds
      assert_eq( 0, dd_call( $db, $proc, 'alice', array_merge( array( $id ), dd_extra( $proc ) ) ), "$proc succeeds once the failure is gone" );
      $n++;
    }
  }
  assert_eq( 36, $n, 'cases run' );
}

function test_dd_a2_the_old_procedures_left_a_partial_delete()
{
  if ( env( 'US3_TEST_ORACLE_SQL_DIR', '' ) === '' )
  {
    echo "     (skipped: US3_TEST_ORACLE_SQL_DIR not set)\n";
    return;
  }
  dd_seed( true );
  $before = dd_state( true );
  dd_arm( 'experiment', 1, 'signal', 0, true );
  $db = dd_connect( 'fixture', true );
  $s  = dd_call( $db, 'delete_experiment', 'alice', array( 10 ) );
  dd_disarm( true );
  assert_true( $s === 'E1644', 'old procedure returns the injected error' );
  assert_true( dd_state( true ) !== $before, 'the old procedure left a partial delete, so the failure test can tell the difference' );
}

function test_dd_a3_a_database_constraint_failure_rolls_everything_back()
{
  dd_seed();
  $f = dd_connect( 'fixture' );
  $f->query( "INSERT INTO pcsa_modelrecs ( mrecsID, editedDataID, modelID, mrecsGUID ) VALUES ( 1, 203, 302, UUID() )" );
  $f->close();
  $before = dd_state();
  $db     = dd_connect();
  $status = dd_call( $db, 'delete_experiment', 'alice', array( 10 ) );
  assert_true( is_string( $status ) && $status[0] === 'E', 'the foreign key refuses the delete' );
  assert_eq( $before, dd_state(), 'nothing was deleted' );
}

function test_dd_a4_inside_a_callers_transaction_only_this_calls_writes_are_undone()
{
  dd_seed();
  $f = dd_connect( 'fixture' );
  $f->query( 'START TRANSACTION' );
  $f->query( "INSERT INTO experimentRunReservation ( personID, runID ) VALUES ( 3, 'CALLERS' )" );
  dd_arm( 'rawData', 1 );
  $s = dd_call( $f, 'delete_experiment', 'alice', array( 10 ) );
  dd_disarm();
  assert_true( is_string( $s ) && $s[0] === 'E', 'the failure reaches the caller' );
  assert_eq( 1, q1( $f, "SELECT COUNT(*) FROM experimentRunReservation WHERE runID = 'CALLERS'" ), 'the callers own write is still there' );
  assert_eq( 2, q1( $f, 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'the raw data of E10 is back' );
  assert_eq( 3, q1( $f, 'SELECT COUNT(*) FROM editedData WHERE rawDataID IN ( 101, 102 )' ), 'the edits are back' );

  // A success inside the callers transaction waits for the caller to commit
  assert_eq( 0, dd_call( $f, 'delete_rawData', 'alice', array( 10 ) ), 'joined delete' );
  assert_eq( 2, dd_count( 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'not visible to others before the commit' );
  $f->query( 'ROLLBACK' );
  assert_eq( 2, dd_count( 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'a rollback by the caller undoes it' );
  $f->query( 'START TRANSACTION' );
  assert_eq( 0, dd_call( $f, 'delete_rawData', 'alice', array( 10 ) ), 'joined delete again' );
  $f->query( 'COMMIT' );
  assert_eq( 0, dd_count( 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'the commit makes it durable' );
}

// Scope of the new per-record entries

function test_dd_b1_a_raw_record_delete_removes_one_record_not_the_whole_run()
{
  dd_seed();
  $db = dd_connect();
  assert_eq( 0, dd_call( $db, 'delete_rawData_record', 'alice', array( 101, null ) ), 'status' );
  $s = dd_state();
  assert_eq( array( 102, 111, 121, 131, 141, 151, 161 ), array_map( 'intval', array_column( $s['rawData'], 'rawDataID' ) ), 'only raw 101 is gone' );
  assert_eq( array( 203, 211, 221, 231, 241, 251, 261 ), array_map( 'intval', array_column( array_filter( $s['editedData'], function ( $r ) { return $r['editedDataID'] != 1; } ), 'editedDataID' ) ), 'edits of 101 gone, others stay' );
  assert_eq( array( 302, 311, 321, 331, 341 ), array_map( 'intval', array_column( $s['model'], 'modelID' ) ), 'models of its edits gone' );
  assert_eq( array(), $s['noise'], 'noise gone' );
  assert_eq( array(), $s['reportDocument'], 'documents of its edits gone' );
  assert_eq( 1, count( $s['report'] ), 'the report of the run stays' );
  assert_eq( 10, (int) $s['experiment'][0]['experimentID'], 'the experiment stays' );
  // The legacy name still deletes the whole run's raw data
  assert_eq( 0, dd_call( $db, 'delete_rawData', 'alice', array( 10 ) ), 'legacy status' );
  assert_eq( 0, dd_count( 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'legacy removes the rest' );
}

function test_dd_b2_an_edit_delete_removes_one_edit()
{
  dd_seed();
  $db = dd_connect();
  assert_eq( 0, dd_call( $db, 'delete_editedData_checked', 'alice', array( 201, null ) ), 'status' );
  $s = dd_state();
  assert_eq( array( 1, 202, 203, 211, 221, 231, 241, 251, 261 ), array_map( 'intval', array_column( $s['editedData'], 'editedDataID' ) ), 'only edit 201 is gone' );
  assert_eq( array( 302, 311, 321, 331, 341 ), array_map( 'intval', array_column( $s['model'], 'modelID' ) ), 'its model is gone' );
  assert_eq( array(), $s['noise'], 'its noise is gone' );
  assert_eq( array(), $s['reportDocument'], 'its document is gone' );
  assert_eq( 2, count( $s['rawData'] ) - 6, 'raw data stays' );
}

function test_dd_b3_the_placeholder_edit_cannot_be_deleted()
{
  dd_seed();
  $db = dd_connect();
  foreach ( array( 'delete_editedData' => array( 1 ), 'delete_editedData_checked' => array( 1, null ) ) as $proc => $args )
    foreach ( array( 'alice', 'admin', 'badpw' ) as $who )
      assert_eq( 510, dd_call( $db, $proc, $who, $args ), "$proc on the placeholder as $who" );
  assert_eq( 1, dd_count( 'SELECT COUNT(*) FROM editedData WHERE editedDataID = 1' ), 'placeholder stays' );
}

// Use checks

function test_dd_c1_a_run_a_gmp_run_names_is_refused_by_the_checked_entries_only()
{
  dd_seed();
  $db = dd_connect();
  $before = dd_state();
  assert_eq( 564, dd_call( $db, 'delete_rawData_record', 'alice', array( 121, null ) ), 'raw record of an autoflow run' );
  assert_eq( 564, dd_call( $db, 'delete_editedData_checked', 'alice', array( 221, null ) ), 'edit of an autoflow run' );
  assert_eq( 564, dd_call( $db, 'delete_rawData_record', 'alice', array( 161, null ) ), 'raw record of a run in the autoflow history' );
  assert_eq( 564, dd_call( $db, 'delete_editedData_checked', 'alice', array( 261, null ) ), 'edit of a run in the autoflow history' );
  assert_eq( $before, dd_state(), 'a refusal changes nothing' );
  // The legacy names have no such check: the failed-run clean-up and the replace flows must still work
  assert_eq( 0, dd_call( $db, 'delete_editedData', 'alice', array( 221 ) ), 'legacy edit delete' );
  assert_eq( 0, dd_call( $db, 'delete_rawData', 'alice', array( 30 ) ), 'legacy raw delete' );
  assert_eq( 0, dd_call( $db, 'clear_data_for_experiment', 'alice', array( 60 ) ), 'legacy clear' );
  assert_eq( 0, dd_call( $db, 'delete_experiment', 'alice', array( 30 ) ), 'legacy delete' );
}

// The clear is refused for the data of a signed run, whichever way it was signed, and only for that
function test_dd_c4_the_data_of_a_signed_run_is_not_deleted()
{
  $signed = '{\"to_sign\":[],\"signed\":[{\"2. Test, alice\":{\"Comment\":\"ok\"}}]}';
  $cases = array(
    'assigned, not signed'      => array( 0,   'Esign',        '{\"to_sign\":[\"2. Test, alice\"],\"signed\":[]}', 'RUNH', 'NO', 'INSTRUMENT' ),
    'no signing status yet'     => array( 0,   'Esign',        null,    'RUNH',      'NO',        'INSTRUMENT' ),
    'one signature'             => array( 564, 'Esign',        $signed, 'RUNH',      'NO',        'INSTRUMENT' ),
    'signing complete'          => array( 564, 'EsignHistory', $signed, 'RUNH',      'NO',        'INSTRUMENT' ),
    'second of two run IDs'     => array( 564, 'EsignHistory', $signed, 'RUNZ,RUNH', 'NO',        'INSTRUMENT' ),
    'another run of like name'  => array( 0,   'EsignHistory', $signed, 'RUNH2',     'NO',        'INSTRUMENT' ),
    'data given up before'      => array( 0,   'EsignHistory', $signed, 'RUNH',      'Processed', 'INSTRUMENT' ),
    'disk data stays its own'   => array( 564, 'EsignHistory', $signed, 'RUNH',      'Processed', 'dataDiskAUC:Absorbance' ) );
  $left = array( 'delete_rawData' => 'rawData', 'delete_experiment' => 'experiment', 'clear_data_for_experiment' => 'experiment' );
  foreach ( $cases as $what => list( $want, $table, $status, $file, $dev, $source ) )
    foreach ( $left as $proc => $gone )
    {
      dd_seed();
      $f = dd_connect( 'fixture' );
      foreach ( array( 'autoflowGMPReportEsign', 'autoflowGMPReportEsignHistory' ) as $t )
        $f->query( "TRUNCATE TABLE $t" );
      $f->query( "UPDATE autoflowHistory SET filename = '$file', devRecord = '$dev', dataSource = '$source' WHERE ID = 1" );
      $f->query( "INSERT INTO autoflowGMPReport$table SET ID = 1, autoflowID = 1, eSignStatusJson = " . ( $status === null ? 'NULL' : "'$status'" ) );
      // The live run 1 shares the ID in this fixture, so it must not be the one that is found
      $f->query( 'DELETE FROM autoflow WHERE ID = 1' );
      $db = dd_connect();
      $before = dd_state();
      assert_eq( $want, dd_call( $db, 'check_run_data_clear', 'alice', array( 'RUNH' ) ), "$what: asked first" );
      assert_eq( $before, dd_state(), "$what: asking changes nothing" );
      assert_eq( $want, dd_call( $db, $proc, 'alice', array( 60 ) ), "$what: $proc" );
      if ( $want !== 0 )
        assert_eq( $before, dd_state(), "$what: $proc changed nothing" );
      else
        assert_eq( 0, dd_count( "SELECT COUNT(*) FROM $gone WHERE experimentID = 60" ), "$what: $proc deleted" );
      foreach ( array( 'autoflowGMPReportEsign', 'autoflowGMPReportEsignHistory' ) as $t )
        $f->query( "TRUNCATE TABLE $t" );
    }
}

function test_dd_c2_a_model_the_gmp_framework_made_is_refused()
{
  dd_seed();
  $db = dd_connect();
  assert_eq( 564, dd_call( $db, 'delete_editedData_checked', 'alice', array( 231, null ) ), 'edit with a linked 2DSA_IT model' );
  assert_eq( 564, dd_call( $db, 'delete_rawData_record', 'alice', array( 131, null ) ), 'raw record with a linked 2DSA_IT model' );
  assert_eq( 1, dd_count( 'SELECT COUNT(*) FROM model WHERE modelID = 331' ), 'the model stays' );
  // A link under a key the Manage Data tool does not read does not block, as in the tool
  assert_eq( 0, dd_call( $db, 'delete_editedData_checked', 'alice', array( 241, null ) ), 'link under another key' );
}

function test_dd_c3_a_run_that_names_a_rotor_calibration_is_refused()
{
  dd_seed();
  $db = dd_connect();
  $before = dd_state();
  assert_eq( 512, dd_call( $db, 'delete_experiment', 'alice', array( 50 ) ), 'delete_experiment' );
  assert_eq( 512, dd_call( $db, 'clear_data_for_experiment', 'alice', array( 50 ) ), 'clear_data_for_experiment' );
  assert_eq( $before, dd_state(), 'nothing changed' );
  assert_eq( 0, dd_call( $db, 'delete_rawData', 'alice', array( 50 ) ), 'the raw data delete has no such check' );
}

// Revision check, permissions of the new entries, capabilities, grants

function test_dd_d1_a_stale_row_version_is_refused()
{
  dd_seed();
  $db  = dd_connect();
  $rev = dd_version( 'rawData', 'rawDataID', 101 );
  $f   = dd_connect( 'fixture' );
  $f->query( "UPDATE rawData SET label = 'changed' WHERE rawDataID = 101" );
  $f->close();
  $before = dd_state();
  assert_eq( 565, dd_call( $db, 'delete_rawData_record', 'alice', array( 101, $rev ) ), 'stale raw record' );
  assert_eq( $before, dd_state(), 'nothing deleted' );
  $rev = dd_version( 'rawData', 'rawDataID', 101 );
  assert_eq( 0, dd_call( $db, 'delete_rawData_record', 'alice', array( 101, $rev ) ), 'current version' );

  $erev = dd_version( 'editedData', 'editedDataID', 211 );
  $f    = dd_connect( 'fixture' );
  $f->query( "UPDATE editedData SET label = 'changed' WHERE editedDataID = 211" );
  $f->close();
  assert_eq( 565, dd_call( $db, 'delete_editedData_checked', 'carol', array( 211, $erev ) ), 'stale edit' );
  assert_eq( 1, dd_count( 'SELECT COUNT(*) FROM editedData WHERE editedDataID = 211' ), 'edit stays' );
}

function test_dd_d2_the_new_entries_check_the_same_permission_as_the_legacy_ones()
{
  foreach ( array( 'alice', 'carol', 'admin', 'zero', 'badpw' ) as $who )
  {
    dd_seed();
    $db     = dd_connect();
    $legacy = dd_call( $db, 'delete_rawData', $who, array( 10 ) );
    dd_seed();
    $raw    = dd_call( $db, 'delete_rawData_record', $who, array( 101, null ) );
    dd_seed();
    $legacyEdit = dd_call( $db, 'delete_editedData', $who, array( 201 ) );
    dd_seed();
    $edit   = dd_call( $db, 'delete_editedData_checked', $who, array( 201, null ) );
    assert_eq( $legacy, $raw, "raw record delete as $who" );
    assert_eq( $legacyEdit, $edit, "edit delete as $who" );
  }
  dd_seed();
  $db = dd_connect();
  assert_eq( 509, dd_call( $db, 'delete_rawData_record', 'alice', array( 9999, null ) ), 'missing raw record' );
  assert_eq( 508, dd_call( $db, 'delete_editedData_checked', 'alice', array( 9999, null ) ), 'missing edit, as the legacy delete reports it' );
}

function test_dd_d3_capabilities_and_grants()
{
  dd_seed();
  $db   = dd_connect();
  $sets = dd_sets_for( $db, 'data_delete_capabilities', 'alice', array() );
  $ops  = array_column( $sets[0], 'operation' );
  sort( $ops );
  assert_eq( array( 'atomic_deletes', 'delete_editedData_checked', 'delete_rawData_record' ), $ops, 'operations' );
  assert_eq( 'OK', $sets[0][0]['outcome'], 'outcome' );
  $bad = dd_sets_for( $db, 'data_delete_capabilities', 'badpw', array() );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credentials' );

  // The shared body is not granted to the application account
  $denied = 0;
  try
  {
    $db->query( "CALL expdel_core( '" . dd_people()['alice'][0] . "', 'analyst-pw', 'edit', 201, 0, NULL, 'x' )" );
  }
  catch ( mysqli_sql_exception $e )
  {
    $denied = $e->getCode();
  }
  assert_eq( 1370, $denied, 'expdel_core is not executable by the application account' );
}

function dd_sets_for( $db, $proc, $who, $args )
{
  $p   = dd_people()[ $who === 'badpw' ? 'alice' : $who ];
  $pw  = $who === 'badpw' ? 'wrong' : $p[1];
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                           array_merge( array( $p[0], $pw ), $args ) ) ) . ')' );
}

// Locking: deletes and the check wait for each other without a deadlock

function test_dd_e1_two_deletes_on_one_run_wait_for_each_other_and_both_finish()
{
  dd_seed();
  dd_arm( 'rawData', 1, 'sleep', 2 );
  $a = dd_connect();
  $b = dd_connect();
  $a->query( dd_sql( $a, 'delete_rawData_record', 'alice', array( 101, null ) ), MYSQLI_ASYNC );
  usleep( 700000 );
  $t0 = microtime( true );
  $b->query( dd_sql( $b, 'delete_experiment', 'alice', array( 10 ) ), MYSQLI_ASYNC );
  $ra = $a->reap_async_query();
  $rb = $b->reap_async_query();
  assert_true( microtime( true ) - $t0 > 0.5, 'the second delete waited for the first' );
  assert_eq( 0, (int) $ra->fetch_all( MYSQLI_ASSOC )[0]['status'], 'first delete' );
  assert_eq( 0, (int) $rb->fetch_all( MYSQLI_ASSOC )[0]['status'], 'second delete' );
  dd_disarm();
  assert_eq( 0, dd_count( 'SELECT COUNT(*) FROM experiment WHERE experimentID = 10' ), 'the experiment is gone' );
  assert_eq( 0, dd_count( 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'its raw data is gone' );
}

function test_dd_e2_a_delete_waits_for_a_raw_record_delete_that_is_checking_the_run()
{
  // The check and the delete are one unit: a run row change that arrives between them cannot slip in
  dd_seed();
  $a = dd_connect( 'fixture' );
  $a->query( 'START TRANSACTION' );
  $a->query( 'SELECT experimentID FROM experiment WHERE experimentID = 30 FOR UPDATE' );
  $b = dd_connect();
  $b->query( dd_sql( $b, 'delete_experiment', 'alice', array( 30 ) ), MYSQLI_ASYNC );
  usleep( 500000 );
  assert_eq( 1, dd_count( 'SELECT COUNT(*) FROM experiment WHERE experimentID = 30' ), 'the delete is still waiting' );
  $a->query( "UPDATE experiment SET label = 'seen' WHERE experimentID = 30" );
  $a->query( 'COMMIT' );
  $r = $b->reap_async_query();
  assert_eq( 0, (int) $r->fetch_all( MYSQLI_ASSOC )[0]['status'], 'the delete ran after the other transaction ended' );
  assert_eq( 0, dd_count( 'SELECT COUNT(*) FROM experiment WHERE experimentID = 30' ), 'and the run is gone' );
}
