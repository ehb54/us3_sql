<?php
// Procedure fixes. Each test fails against the procedures on main.

function last_login( $id )
{
  return q1( connect( 'app' ), "SELECT lastLogin FROM people WHERE personID = $id" );
}

function test_coordinated_calls_neither_write_nor_lock_last_login()
{
  $id  = person( 'analyst2' )[2];
  $app = connect( 'app' );
  $app->query( "UPDATE people SET lastLogin = '2001-01-01 00:00:00' WHERE personID = $id" );

  // Another session holds the caller's people row
  $holder = connect( 'app' );
  $holder->query( 'START TRANSACTION' );
  $holder->query( "SELECT personID FROM people WHERE personID = $id FOR UPDATE" );

  $db = connect();
  $db->query( 'SET SESSION innodb_lock_wait_timeout = 1' );
  $db->query( 'SET @US3_COORDINATED = 1' );
  list( $guid, $pw ) = person( 'analyst2' );
  // check_user
  $r = call_proc( $db, 'get_person_info', 'analyst2', array( $id ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by GUID' );
  // check_user_email, through validate_user
  $r = multi( $db, "CALL validate_user( '', 'analyst2@example.org', '$pw' )" );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by email' );
  $holder->query( 'ROLLBACK' );

  assert_eq( '2001-01-01 00:00:00', last_login( $id ), 'lastLogin untouched while coordinated' );

  $db->query( 'SET @US3_COORDINATED = NULL' );
  call_proc( $db, 'get_person_info', 'analyst2', array( $id ) );
  assert_true( last_login( $id ) > '2001-01-01 00:00:00', 'lastLogin written outside coordinated work' );
}

function test_a_read_only_report_session_writes_nothing_at_login()
{
  $id  = person( 'analyst2' )[2];
  $app = connect( 'app' );
  $app->query( "UPDATE people SET lastLogin = '2001-01-01 00:00:00' WHERE personID = $id" );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "REPLACE INTO authPasswordFailure ( personID, failures, firstFailure ) VALUES ( $id, 1, UTC_TIMESTAMP() )" );
  $failures = "SELECT COUNT(*) FROM authPasswordFailure WHERE personID = $id";

  $db = connect();
  $db->query( 'SET @US3_NO_LOGIN_UPDATE = 1' );
  list( $guid, $pw ) = person( 'analyst2' );
  $r = call_proc( $db, 'get_person_info', 'analyst2', array( $id ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by GUID' );
  $r = multi( $db, "CALL validate_user( '', 'analyst2@example.org', '$pw' )" );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by email' );
  // The report program refuses a session whose reads wrote any row.
  $writes = $db->query( "SHOW SESSION STATUS WHERE Variable_name IN ( 'Handler_write', 'Handler_update', 'Handler_delete' )" )->fetch_all();
  assert_eq( 0, (int) array_sum( array_column( $writes, 1 ) ), 'rows written' );
  assert_eq( '2001-01-01 00:00:00', last_login( $id ), 'lastLogin untouched' );
  assert_eq( 1, (int) q1( $root, $failures ), 'the failure count is kept' );

  $db->query( 'SET @US3_NO_LOGIN_UPDATE = NULL' );
  call_proc( $db, 'get_person_info', 'analyst2', array( $id ) );
  assert_true( last_login( $id ) > '2001-01-01 00:00:00', 'lastLogin written by an ordinary session' );
  assert_eq( 0, (int) q1( $root, $failures ), 'and the failure count cleared' );
}

function test_delete_aprofile_deletes_the_profile_and_its_reports_for_the_protocol_owner()
{
  $db  = connect();
  $app = connect( 'app' );
  $rep = new_report_row( $app );
  $app->query( "INSERT INTO autoflowReportItem ( reportGUID, reportID, type, method ) VALUES ( UUID(), $rep, 's', 'raw' )" );
  $guid = uuid();
  call_proc( $db, 'new_aprofile', 'analyst', array( $guid, 'pf-profile', profile_xml( array( "$rep" ) ), '{}', '{}' ) );
  $prof = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  $app->query( "INSERT INTO protocol ( protocolGUID, description, xml, optimaHost ) VALUES ( '$guid', 'pf-protocol', '', '' )" );
  $app->query( "INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( {$app->insert_id}, 2 )" );

  $r = call_proc( $db, 'delete_aprofile', 'analyst2', array( $prof ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'not the protocol owner' );
  assert_eq( 1, q1( $app, "SELECT COUNT(*) FROM analysisprofile WHERE aprofileID = $prof" ), 'kept' );

  $r = call_proc( $db, 'delete_aprofile', 'analyst', array( $prof ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'owner deletes' );
  assert_eq( 0, q1( $app, "SELECT COUNT(*) FROM analysisprofile WHERE aprofileID = $prof" ), 'profile gone' );
  assert_eq( 0, q1( $app, "SELECT COUNT(*) FROM autoflowReport WHERE reportID = $rep" ), 'report gone' );
  assert_eq( 0, q1( $app, "SELECT COUNT(*) FROM autoflowReportItem WHERE reportID = $rep" ), 'report items gone' );
}

function speedstep_args( $exp )
{
  return array( $exp, 10, 1, 0.0, 0, 0.0, 40000, 400, 1, 1.0, 2.0, 1, 2, 40000, 40000.0, 1.0 );
}

function test_cell_and_speedstep_inserts_keep_foreign_key_checks()
{
  $db = connect();
  list( , $exp ) = new_experiment_call( $db, 'analyst', 'pf-fk-' . uniqid(), 2 );

  // The experiment row is share-locked by the foreign-key check, so a writer holding it blocks the insert
  $holder = connect( 'app' );
  $holder->query( 'START TRANSACTION' );
  $holder->query( "SELECT experimentID FROM experiment WHERE experimentID = $exp FOR UPDATE" );
  $db->query( 'SET SESSION innodb_lock_wait_timeout = 1' );
  $waited = false;
  try
  {
    call_proc( $db, 'new_speedstep', 'analyst', speedstep_args( $exp ) );
  }
  catch ( mysqli_sql_exception $e )
  {
    $waited = ( $e->getCode() === 1205 );
  }
  $holder->query( 'ROLLBACK' );
  assert_true( $waited, 'new_speedstep checks its experiment reference' );

  $r = call_proc( $db, 'new_speedstep', 'analyst', speedstep_args( $exp ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'speedstep saved' );

  // A centerpiece the database does not know is stored as unknown rather than as a broken reference
  $r = call_proc( $db, 'new_cell_experiment', 'analyst', array( uuid(), '1', 1, 987654, $exp ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'cell with unknown centerpiece saved' );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM cell WHERE experimentID = $exp AND abstractCenterpieceID IS NULL" ), 'unknown centerpiece stored as null' );
  $r = call_proc( $db, 'new_cell_experiment', 'analyst', array( uuid(), '2', 2, 1, $exp ) );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM cell WHERE experimentID = $exp AND abstractCenterpieceID = 1" ), 'known centerpiece kept' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@FOREIGN_KEY_CHECKS' ), 'session foreign-key checks untouched' );
}

// A raw record and an edit for an experiment. Returns [rawDataID, editedDataID].
function make_edit( $exp )
{
  $app = connect( 'app' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $app->query( "INSERT INTO rawData ( rawDataGUID, label, filename, experimentID, solutionID, channelID )
                VALUES ( UUID(), 'pf', 'pf.auc', $exp, 1, 1 )" );
  $raw = $app->insert_id;
  $app->query( "INSERT INTO editedData ( rawDataID, editGUID, label, filename ) VALUES ( $raw, UUID(), 'pf', 'pf.xml' )" );
  return array( $raw, $app->insert_id );
}

function make_mrecs( $edit, $descr )
{
  $app = connect( 'app' );
  $app->query( "INSERT INTO pcsa_modelrecs ( editedDataID, modelID, mrecsGUID, description ) VALUES ( $edit, 0, UUID(), '$descr' )" );
  return $app->insert_id;
}

function test_delete_run_pcsa_recs_deletes_only_the_callers_run()
{
  $db = connect();
  list( , $mine )   = new_experiment_call( $db, 'analyst', 'pf_run', 2 );
  list( , $theirs ) = new_experiment_call( $db, 'admin', 'pfXrun', 3 );
  list( , $e1 ) = make_edit( $mine );
  list( , $e2 ) = make_edit( $theirs );
  $m1 = make_mrecs( $e1, 'pf_run.1A.260.mrecs' );
  // Another investigator's run whose name the old LIKE pattern matched ('_' is a wildcard)
  $m2 = make_mrecs( $e2, 'pfXrun.1A.260.mrecs' );

  $r = call_proc( $db, 'delete_run_pcsa_recs', 'analyst', array( 'pf_run' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'deleted' );
  assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM pcsa_modelrecs WHERE mrecsID = $m1" ), 'own run deleted' );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM pcsa_modelrecs WHERE mrecsID = $m2" ), 'other investigator kept' );

  // Another investigator cannot delete the run's records by naming the run
  $m3 = make_mrecs( $e1, 'pf_run.2B.280.mrecs' );
  call_proc( $db, 'delete_run_pcsa_recs', 'analyst2', array( 'pf_run' ) );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM pcsa_modelrecs WHERE mrecsID = $m3" ), 'not the owner' );
}

// Runs a statement and returns the result sets received before any error, and the error.
function sets_before_error( $db, $sql )
{
  $sets  = array();
  $error = null;
  try
  {
    $db->multi_query( $sql );
    do
    {
      $r = $db->store_result();
      if ( $r instanceof mysqli_result )
        $sets[] = $r->fetch_all( MYSQLI_ASSOC );
    } while ( $db->more_results() && $db->next_result() );
  }
  catch ( mysqli_sql_exception $e )
  {
    $error = $e->getMessage();
  }
  return array( $sets, $error );
}

// A trigger that makes the procedure's write fail, so a status sent before the write shows up.
function with_failing_trigger( $table, $event, $condition, $fn )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "CREATE TRIGGER pf_fail BEFORE $event ON $table FOR EACH ROW
                 IF $condition THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'pf write refused'; END IF" );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( 'DROP TRIGGER pf_fail' );
  }
}

function call_sql( $db, $proc, $who, $args )
{
  list( $guid, $pw ) = person( $who );
  $all = array_merge( array( $guid, $pw ), $args );
  return "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
}

function assert_no_status_before_failed_write( $db, $sql, $what )
{
  list( $sets, $error ) = sets_before_error( $db, $sql );
  assert_true( $error !== null && strpos( $error, 'pf write refused' ) !== false, "$what write failed: " . var_export( $error, true ) );
  assert_eq( array(), $sets, "$what sent no status before its write" );
}

function test_status_is_returned_after_the_write()
{
  $db  = connect();
  $app = connect( 'app' );

  $app->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID ) VALUES ( 424242 )" );
  $rep = $app->insert_id;
  with_failing_trigger( 'autoflowGMPReport', 'DELETE', '1', function () use ( $db, $rep ) {
    assert_no_status_before_failed_write( $db, call_sql( $db, 'clear_autoflowGMPReportRecord', 'admin', array( $rep ) ), 'clear_autoflowGMPReportRecord' );
  } );

  $app->query( "INSERT INTO referenceScan ( instrumentID, personID, type, experimentIDs, referenceTime, nWavelength, nPoints, startWavelength, stopWavelength )
                VALUES ( 1, 2, 'RI', '1', CURDATE(), 1, 1, 200, 300 )" );
  $scan = $app->insert_id;
  with_failing_trigger( 'referenceScan', 'UPDATE', '1', function () use ( $db, $scan ) {
    assert_no_status_before_failed_write( $db, call_sql( $db, 'clear_referenceScanRecord', 'admin', array( $scan ) ), 'clear_referenceScanRecord' );
  } );

  foreach ( array( 'set_person_grev_status', 'unset_person_grev_status', 'set_person_gappr_status', 'unset_person_gappr_status' ) as $proc )
  {
    $app->query( "UPDATE people SET gmpReviewerRole = IF( '$proc' LIKE 'unset%', 'APPROVER', 'NONE' ) WHERE personID = 3" );
    with_failing_trigger( 'people', 'UPDATE', 'NOT ( NEW.gmpReviewerRole <=> OLD.gmpReviewerRole )', function () use ( $db, $proc ) {
      assert_no_status_before_failed_write( $db, call_sql( $db, $proc, 'admin', array( 3 ) ), $proc );
    } );
  }
}

function test_gmp_roles_need_an_administrator()
{
  $db  = connect();
  $app = connect( 'app' );
  $app->query( "UPDATE people SET gmpReviewerRole = 'NONE' WHERE personID = 3" );
  // Eligibility is set by the levels that manage accounts (4 and 5); a level 3 administrator is refused
  $r = call_proc( $db, 'set_person_gappr_status', 'admin', array( 3 ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'a level 3 administrator is refused' );
  $app->query( "UPDATE people SET userlevel = 4 WHERE personID = 4" );
  foreach ( array( 'set_person_grev_status', 'set_person_gappr_status' ) as $proc )
  {
    $r = call_proc( $db, $proc, 'analyst', array( 3 ) );
    assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], "$proc by an analyst" );
    assert_eq( 'NONE', q1( $app, 'SELECT gmpReviewerRole FROM people WHERE personID = 3' ), "$proc unchanged" );
  }
  $r = call_proc( $db, 'set_person_gappr_status', 'admin', array( 3 ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by an administrator' );
  assert_eq( 'APPROVER', q1( $app, 'SELECT gmpReviewerRole FROM people WHERE personID = 3' ), 'set' );
  $app->query( 'UPDATE people SET userlevel = 3 WHERE personID = 4' );
}

function test_update_person_keeps_the_password_when_the_new_one_is_null_or_empty()
{
  $db  = connect();
  $app = connect( 'app' );
  $fields = array( 3, 'analyst2', 'Test', '', '', '', '', '', 'analyst2@example.org', '' );
  $stored = q1( $app, 'SELECT password FROM people WHERE personID = 3' );
  foreach ( array( null, '' ) as $new )
  {
    $r = call_proc( $db, 'update_person', 'admin', array_merge( $fields, array( $new ) ) );
    assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'update by an administrator' );
    assert_eq( $stored, q1( $app, 'SELECT password FROM people WHERE personID = 3' ), 'password kept for ' . var_export( $new, true ) );
  }
  // Another account's password is not changed by an administrator; the owner changes their own
  call_proc( $db, 'update_person', 'admin', array_merge( $fields, array( 'new-pw' ) ) );
  assert_eq( $stored, q1( $app, 'SELECT password FROM people WHERE personID = 3' ), 'an administrator leaves it' );
  call_proc( $db, 'update_person', 'analyst2', array_merge( $fields, array( 'new-pw' ) ) );
  assert_eq( md5( 'new-pw' ), q1( $app, 'SELECT password FROM people WHERE personID = 3' ), 'the owner sets a new password' );
  $app->query( "UPDATE people SET password = '$stored' WHERE personID = 3" );
}

// A password outside ASCII is hashed from its UTF-8 bytes, as the web pages store it, so it signs in
// from the desktop and a new one set there signs in on the web.
function test_a_password_outside_ascii_is_hashed_as_the_web_hashes_it()
{
  $db = connect();
  $db->set_charset( 'utf8mb4' );
  $app = connect( 'app' );
  list( $guid ) = person( 'analyst2' );
  $stored = q1( $app, 'SELECT password FROM people WHERE personID = 3' );
  $pw  = "p\u{00E4}ss caf\u{00E9}";
  $new = "n\u{00EB}w \u{00FC}";
  $app->query( "UPDATE people SET password = '" . md5( $pw ) . "' WHERE personID = 3" );
  try
  {
    $r = multi( $db, "CALL validate_user( '$guid', '', " . sql_literal( $db, $pw ) . ' )' );
    assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by GUID' );
    $r = multi( $db, "CALL validate_user( '', 'analyst2@example.org', " . sql_literal( $db, $pw ) . ' )' );
    assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'by email' );

    $args = array( $guid, $pw, 3, 'analyst2', 'Test', '', '', '', '', '', 'analyst2@example.org', '', $new );
    $r = multi( $db, 'CALL update_person( ' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $args ) ) . ' )' );
    assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'update_person' );
    assert_eq( md5( $new ), q1( $app, 'SELECT password FROM people WHERE personID = 3' ), 'new password hashed as the web hashes it' );

    $email = 'pf-wide-' . getmypid() . '@example.org';
    // Creating an account needs the highest level
    $level = q1( $app, 'SELECT userlevel FROM people WHERE personID = 4' );
    $app->query( 'UPDATE people SET userlevel = 4 WHERE personID = 4' );
    $r = multi( $db, 'CALL new_person( ' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                array_merge( array_slice( person( 'admin' ), 0, 2 ), array( 'Wide', 'Password', '', '', '', '', '', $email, uuid(), '', $pw ) ) ) ) . ' )' );
    assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'new_person: ' . q1( $db, 'SELECT @US3_LAST_ERROR' ) );
    assert_eq( md5( $pw ), q1( $app, "SELECT password FROM people WHERE email = '$email'" ), 'new account hashed as the web hashes it' );
  }
  finally
  {
    if ( isset( $email ) )
      $app->query( "DELETE FROM people WHERE email = '$email'" );
    if ( isset( $level ) )
      $app->query( 'UPDATE people SET userlevel = ' . (int) $level . ' WHERE personID = 4' );
    $app->query( "UPDATE people SET password = '$stored' WHERE personID = 3" );
  }
}

function test_procedures_that_returned_nothing_return_a_status()
{
  $db = connect();
  list( $run, $req ) = new_run();
  $calls = array(
    array( 'update_autoflow_with_gmpReviewID', array( $run, 5 ) ),
    array( 'update_autoflow_with_statusID', array( $run, 5 ) ),
    array( 'new_autoflow_analysis_stages_record', array( $req ) ),
    array( 'autoflow_liveupdate_status_revert', array( $run ) ),
    array( 'autoflow_import_status_revert', array( $run ) ),
    array( 'autoflow_edit_status_revert', array( $run ) ),
    array( 'autoflow_esigning_status_revert', array( $run ) ),
    array( 'autoflow_stages_revert', array( $run ) ),
    array( 'fitmen_autoflow_analysis_status_revert', array( $req ) ),
    array( 'autoflow_abde_analysis_status_revert', array( $run ) ),
    array( 'autoflow_velmwl_analysis_status_revert', array( $run ) ),
  );
  foreach ( $calls as $c )
  {
    // A run that has not failed is started over by an administrator only
    $sets = call_proc( $db, $c[0], $c[0] === 'autoflow_stages_revert' ? 'admin' : 'analyst', $c[1] );
    assert_eq( 1, count( $sets ), "{$c[0]} returns a result" );
    assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], "{$c[0]} status" );
  }
  foreach ( array( 'update_autoflow_with_gmpReviewID', 'update_autoflow_with_statusID' ) as $p )
    assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), (int) call_proc( $db, $p, 'analyst', array( 999999, 5 ) )[0][0]['status'], "$p of a missing run" );

  $app = connect( 'app' );
  $app->query( "UPDATE autoflow SET expID = 77, optimaName = 'pf-optima', runID = NULL WHERE ID = $run" );
  $sets = call_proc( $db, 'update_autoflow_runid_starttime', 'analyst', array( 77, 1234, 'pf-optima' ) );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], 'run start recorded' );
  assert_eq( 1234, (int) q1( $app, "SELECT runID FROM autoflow WHERE ID = $run" ), 'run ID set' );
  $sets = call_proc( $db, 'update_autoflow_runid_starttime', 'analyst', array( 78, 1234, 'pf-optima' ) );
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), (int) $sets[0][0]['status'], 'missing run' );
}

function columns_of( $table )
{
  return array_map( function ( $r ) { return $r['COLUMN_NAME']; },
    q( connect( 'app' ), "SELECT COLUMN_NAME FROM information_schema.COLUMNS
                          WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$table' ORDER BY ORDINAL_POSITION" ) );
}

function test_live_and_history_tables_keep_the_same_columns_in_the_same_order()
{
  foreach ( array( 'autoflow' => 'autoflowHistory', 'autoflowAnalysis' => 'autoflowAnalysisHistory',
                   'autoflowGMPReportEsign' => 'autoflowGMPReportEsignHistory' ) as $live => $history )
    assert_eq( columns_of( $live ), columns_of( $history ), "$live and $history" );
}

function test_moves_to_history_report_a_missing_row()
{
  $db = connect();
  foreach ( array( 'new_autoflow_history_record', 'new_gmp_review_history_record' ) as $p )
    assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), (int) call_proc( $db, $p, 'analyst', array( 999999 ) )[0][0]['status'], "$p copied nothing" );

  // The copy carries every column, and the history row gets its own version
  $app = connect( 'app' );
  $app->query( "INSERT INTO autoflowGMPReportEsign ( autoflowID, autoflowName, eSignStatusJson, eSignStatusAll )
                VALUES ( 515151, 'pf-esign', '{\"to_sign\":[]}', 'NO' )" );
  $id = $app->insert_id;
  assert_eq( config_code( 'OK' ), (int) call_proc( $db, 'new_gmp_review_history_record', 'admin', array( $id ) )[0][0]['status'], 'copied' );
  $live = q( $app, "SELECT ID, autoflowID, autoflowName, eSignStatusJson, eSignStatusAll, rowVersion FROM autoflowGMPReportEsign WHERE ID = $id" )[0];
  $hist = q( $app, "SELECT ID, autoflowID, autoflowName, eSignStatusJson, eSignStatusAll, rowVersion FROM autoflowGMPReportEsignHistory WHERE ID = $id" )[0];
  assert_true( $hist['rowVersion'] > $live['rowVersion'], 'history row has its own version' );
  unset( $live['rowVersion'], $hist['rowVersion'] );
  assert_eq( $live, $hist, 'columns copied' );
}

function test_uploads_report_a_missing_row()
{
  $db = connect();
  foreach ( array( 'upload_referenceScanData', 'upload_gmpReportData', 'upload_gmpReportData_html', 'upload_gmpReportEsignData' ) as $p )
  {
    $r = call_proc( $db, $p, 'admin', array( 999999, 'x', md5( 'x' ) ) );
    assert_true( (int) $r[0][0]['status'] !== config_code( 'OK' ), "$p of a missing row is not OK" );
  }

  // Re-uploading identical data to an existing row is still OK
  $app = connect( 'app' );
  $app->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID ) VALUES ( 616161 )" );
  $id = $app->insert_id;
  foreach ( array( 1, 2 ) as $n )
    assert_eq( config_code( 'OK' ), (int) call_proc( $db, 'upload_gmpReportData', 'admin', array( $id, 'x', md5( 'x' ) ) )[0][0]['status'], "upload $n" );
}

function test_new_timestate_needs_experiment_permission()
{
  $db  = connect();
  list( , $exp ) = new_experiment_call( $db, 'analyst', 'pf-perm-' . uniqid(), 2 );

  // new_timestate: another user cannot add a timestate to this experiment
  $r = call_proc( $db, 'new_timestate', 'analyst2', array( $exp, 'pf.tmst', '<x/>' ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'new_timestate by another user' );
  $r = call_proc( $db, 'new_timestate', 'analyst', array( $exp, 'pf.tmst', '<x/>' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'new_timestate by the owner' );
}

function test_update_edited_data_checks_the_old_raw_record()
{
  $db  = connect();
  $app = connect( 'app' );
  list( , $exp ) = new_experiment_call( $db, 'analyst', 'pf-perm-' . uniqid(), 2 );

  // update_editedData: an edit of this experiment cannot be moved to another user's raw record
  list( , $edit ) = make_edit( $exp );
  list( , $other ) = new_experiment_call( $db, 'admin', 'pf-perm-other-' . uniqid(), 3 );
  list( $otherRaw ) = make_edit( $other );
  $r = call_proc( $db, 'update_editedData', 'analyst2', array( $edit, $otherRaw, uuid(), 'x', 'x.xml', '' ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'moving another user\'s edit' );
  assert_eq( $exp, (int) q1( $app, "SELECT r.experimentID FROM editedData e JOIN rawData r USING ( rawDataID ) WHERE e.editedDataID = $edit" ), 'edit not moved' );
}

function pf_private_buffer()
{
  $app = connect( 'app' );
  $app->query( "INSERT INTO buffer ( bufferGUID, description ) VALUES ( UUID(), 'pf-buffer' )" );
  $buf = $app->insert_id;
  $app->query( "INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( $buf, 2, 1 )" );
  return $buf;
}

function test_delete_eprofile_needs_component_permission()
{
  $db  = connect();
  $app = connect( 'app' );
  $buf = pf_private_buffer();

  // delete_eprofile needs permission on the component
  $app->query( "INSERT INTO extinctionProfile ( componentID, componentType, valueType ) VALUES ( $buf, 'Buffer', 'absorbance' )" );
  $r = call_proc( $db, 'delete_eprofile', 'analyst2', array( $buf, 'Buffer' ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'delete_eprofile by another user' );
  assert_eq( 1, q1( $app, "SELECT COUNT(*) FROM extinctionProfile WHERE componentID = $buf AND componentType = 'Buffer'" ), 'profile kept' );
  $r = call_proc( $db, 'delete_eprofile', 'analyst', array( $buf, 'Buffer' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'delete_eprofile by the owner' );
}

// A profile is written by those who may change its record, and read by those who may read it
function test_eprofile_procedures_follow_the_record_permission()
{
  $db   = connect();
  $app  = connect( 'app' );
  $no   = config_code( 'NOTPERMITTED' );
  $one  = function ( $type, $id ) use ( $app ) { return q1( $app, "SELECT xml FROM extinctionProfile WHERE componentID = $id AND componentType = '$type'" ); };
  $get  = function ( $who, $type, $id ) use ( $db ) { return call_proc( $db, 'get_eprofile', $who, array( $id, $type ) ); };
  $make = function ( $type, $person ) use ( $app ) {
    if ( $type === 'Buffer' && $person === 2 )
      return pf_private_buffer();
    $t = $type === 'Sample' ? 'solution' : strtolower( $type );
    $app->query( "INSERT INTO $t ( {$t}GUID, description ) VALUES ( UUID(), 'pf-$t' )" );
    $id = $app->insert_id;
    $app->query( "INSERT INTO {$t}Person ( {$t}ID, personID ) VALUES ( $id, $person )" );
    return $id;
  };
  foreach ( array( 'Buffer', 'Analyte', 'Sample' ) as $type )
  {
    $mine   = $make( $type, 2 );
    $theirs = $make( $type, 3 );
    $new = function ( $who, $xml ) use ( $db, $type, $mine ) {
      return (int) call_proc( $db, 'new_eprofile', $who, array( $mine, $type, 'molarExtinction', $xml ) )[0][0]['status']; };
    $upd = function ( $who, $pid, $id, $xml ) use ( $db, $type ) {
      return (int) call_proc( $db, 'update_eprofile', $who, array( $pid, $id, $type, 'molarExtinction', $xml ) )[0][0]['status']; };

    assert_eq( $no, $new( 'analyst2', '<theirs/>' ), "$type: someone else adds a profile" );
    assert_eq( 0, (int) q1( $app, "SELECT COUNT(*) FROM extinctionProfile WHERE componentID = $mine AND componentType = '$type'" ), "$type: nothing stored" );
    assert_eq( 0, $new( 'analyst', '<mine/>' ), "$type: the owner adds one" );
    $pid = (int) q1( $app, "SELECT profileID FROM extinctionProfile WHERE componentID = $mine AND componentType = '$type'" );

    assert_eq( $no, $upd( 'analyst2', $pid, $mine, '<theirs/>' ), "$type: someone else changes it" );
    assert_eq( $no, $upd( 'analyst2', $pid, $theirs, '<theirs/>' ), "$type: someone else moves it to their record" );
    assert_eq( '<mine/>', $one( $type, $mine ), "$type: unchanged" );
    assert_eq( 0, $upd( 'analyst', $pid, $mine, '<mine2/>' ), "$type: the owner changes it" );
    assert_eq( 0, $upd( 'admin', $pid, $mine, '<admin/>' ), "$type: an administrator changes it" );

    assert_eq( '<admin/>', $get( 'analyst', $type, $mine )[1][0]['xml'], "$type: the owner reads it" );
    assert_eq( '<admin/>', $get( 'admin', $type, $mine )[1][0]['xml'], "$type: an administrator reads it" );
    $other = $get( 'analyst2', $type, $mine );
    assert_eq( $no, (int) $other[0][0]['status'], "$type: someone else is refused" );
    assert_eq( 1, count( $other ), "$type: and gets no rows" );
    list( $guid, $pw ) = person( 'analyst2' );
    assert_eq( 0, (int) q1( $db, "SELECT count_eprofile( '$guid', '$pw', $mine, '$type' )" ), "$type: nor a count" );
  }
  $public = pf_private_buffer();
  $app->query( "UPDATE bufferPerson SET personID = 3, private = 0 WHERE bufferID = $public" );
  $app->query( "INSERT INTO extinctionProfile ( componentID, componentType, valueType, xml ) VALUES ( $public, 'Buffer', 'molarExtinction', '<public/>' )" );
  assert_eq( '<public/>', $get( 'analyst', 'Buffer', $public )[1][0]['xml'], 'anyone reads the profile of a public buffer' );
  assert_eq( $no, (int) call_proc( $db, 'new_eprofile', 'analyst', array( $public, 'Buffer', 'molarExtinction', '<x/>' ) )[0][0]['status'], 'but not writes it' );
}

function test_new_solution_buffer_needs_a_readable_buffer()
{
  $db  = connect();
  $app = connect( 'app' );
  $buf = pf_private_buffer();

  // new_solutionBuffer: another user's private buffer cannot be linked; a public one can
  $guid = uuid();
  $app->query( "INSERT INTO solution ( solutionGUID, description ) VALUES ( '$guid', 'pf-solution' )" );
  $sol = $app->insert_id;
  $app->query( "INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( $sol, 3 )" );
  $r = call_proc( $db, 'new_solutionBuffer', 'analyst2', array( $sol, $buf, '' ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'private buffer of another user' );
  $app->query( "UPDATE bufferPerson SET private = 0 WHERE bufferID = $buf" );
  $r = call_proc( $db, 'new_solutionBuffer', 'analyst2', array( $sol, $buf, '' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'public buffer' );
}

function test_set_autoflow_auto_increment_checks_the_caller_and_handles_an_empty_history()
{
  $db  = connect();
  $app = connect( 'app' );
  $app->query( 'DELETE FROM autoflowHistory' );

  list( $guid ) = person( 'analyst' );
  $sets = multi( $db, "CALL set_autoflow_auto_increment( '$guid', 'wrong', '" . cfg( 'db' ) . "' )" );
  assert_true( (int) $sets[0][0]['status'] !== config_code( 'OK' ), 'bad password refused' );

  $sets = call_proc( $db, 'set_autoflow_auto_increment', 'analyst', array( cfg( 'db' ) ) );
  assert_eq( 1, count( $sets ), 'one result set' );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], 'empty history' );
  assert_true( (int) $sets[0][0]['autoIncrement'] >= 1, 'counter returned' );
}

function test_experiment_deletes_return_only_their_own_status()
{
  $db = connect();
  foreach ( array( 'delete_experiment', 'delete_rawData', 'clear_data_for_experiment' ) as $proc )
  {
    // An experiment with no report: delete_report used to report NO_REPORT, first and as the outer status
    list( , $exp ) = new_experiment_call( $db, 'analyst', 'pf-del-' . uniqid(), 2 );
    make_edit( $exp );
    $sets = call_proc( $db, $proc, 'analyst', array( $exp ) );
    assert_eq( 1, count( $sets ), "$proc returns one result" );
    assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], "$proc status" );
    assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM rawData WHERE experimentID = $exp" ), "$proc deleted the raw data" );

    // With two reports, both go
    list( , $exp ) = new_experiment_call( $db, 'analyst', 'pf-del2-' . uniqid(), 2 );
    $app = connect( 'app' );
    foreach ( array( 1, 2 ) as $n )
    {
      $app->query( "INSERT INTO report ( reportGUID, experimentID, runID, title ) VALUES ( UUID(), $exp, 'r', 't' )" );
      $app->query( "INSERT INTO reportPerson ( reportID, personID ) VALUES ( {$app->insert_id}, 2 )" );
    }
    $sets = call_proc( $db, $proc, 'analyst', array( $exp ) );
    assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], "$proc with reports" );
    assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM report WHERE experimentID = $exp" ), "$proc deleted the reports" );
  }
}

function test_selecting_an_instrument_by_id_unselects_its_lab_neighbours()
{
  $db  = connect();
  $app = connect( 'app' );
  $app->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'pf-lab' )" );
  $lab = $app->insert_id;
  $ids = array();
  foreach ( array( 'pf-a', 'pf-b', 'pf-c' ) as $n )
  {
    $app->query( "INSERT INTO instrument ( labID, name, radialCalID, selected, opsys1, opsys2, opsys3 ) VALUES ( $lab, '$n', 0, 1, 'UV/visible', '(not installed)', '(not installed)' )" );
    $ids[] = $app->insert_id;
  }
  $r = call_proc( $db, 'update_instrument_select_by_id', 'analyst', array( $ids[1] ) );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], 'administrators only' );
  $r = call_proc( $db, 'update_instrument_select_by_id', 'admin', array( $ids[1] ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'selected' );
  assert_eq( (string) $ids[1], q1( $app, "SELECT GROUP_CONCAT( instrumentID ) FROM instrument WHERE labID = $lab AND selected = 1" ), 'only that instrument selected' );
}

function new_project_call( $db, $who, $owner )
{
  return (int) call_proc( $db, 'new_project2', $who, array( uuid(), 'g', 'm', 'p', 'e', 'b', 's', 'a', 'd', 'n',
                                                             'pf-project', 'other', $owner ) )[0][0]['status'];
}

function new_protocol_call( $db, $who, $owner )
{
  return (int) call_proc( $db, 'new_protocol', $who, array( $owner, uuid(), 'pf-protocol-' . uniqid(), '<x/>', 'h',
                                                             1, 40000, 1.0, 1, 10, 's1', 's2', 1 ) )[0][0]['status'];
}

function test_records_for_another_investigator_need_an_administrator_or_an_operator()
{
  $db  = connect();
  $app = connect( 'app' );
  $app->query( 'DELETE FROM permits WHERE personID = 3' );
  $notPermitted = config_code( 'NOTPERMITTED' );
  $ok           = config_code( 'OK' );

  // analyst2 holds no operator permit: it may save for itself, not for analyst
  assert_eq( $ok, new_project_call( $db, 'analyst2', 3 ), 'own project' );
  assert_eq( $notPermitted, new_project_call( $db, 'analyst2', 2 ), 'project for another investigator' );
  assert_eq( $notPermitted, new_protocol_call( $db, 'analyst2', 2 ), 'protocol for another investigator' );
  list( $status ) = new_experiment_call( $db, 'analyst2', 'pf-own-' . uniqid(), 2 );
  assert_eq( $notPermitted, $status, 'experiment for another investigator' );

  // An administrator may
  assert_eq( $ok, new_project_call( $db, 'admin', 2 ), 'administrator, project' );
  assert_eq( $ok, new_protocol_call( $db, 'admin', 2 ), 'administrator, protocol' );

  // An operator permitted on another instrument may save projects and protocols, not this experiment
  $app->query( "INSERT INTO instrument ( labID, name, radialCalID, opsys1, opsys2, opsys3 )
                VALUES ( 1, 'pf-other-instrument', 0, 'UV/visible', '(not installed)', '(not installed)' )" );
  $app->query( "INSERT INTO permits ( personID, instrumentID ) VALUES ( 3, {$app->insert_id} )" );
  assert_eq( $ok, new_project_call( $db, 'analyst2', 2 ), 'operator, project' );
  assert_eq( $ok, new_protocol_call( $db, 'analyst2', 2 ), 'operator, protocol' );
  // As the desktop allows: an operator permitted on any instrument may save for an investigator
  list( $status ) = new_experiment_call( $db, 'analyst2', 'pf-op-' . uniqid(), 2 );
  assert_eq( $ok, $status, 'operator of another instrument, experiment' );

  // Permitted on the experiment's instrument, as a GMP operator saving for the investigator
  list( , $inst ) = experiment_setup();
  $app->query( "INSERT INTO permits ( personID, instrumentID ) VALUES ( 3, $inst )" );
  $run = 'pf-op2-' . uniqid();
  list( $status ) = new_experiment_call( $db, 'analyst2', $run, 2 );
  assert_eq( $ok, $status, 'operator of the instrument, experiment' );
  $r = call_proc( $db, 'new_report', 'analyst2', array( uuid(), $run, 't', '<p/>', 2 ) );
  assert_eq( $ok, (int) $r[0][0]['status'], 'operator of the instrument, report' );
  $app->query( "DELETE FROM permits WHERE personID = 3" );
}

function test_esign_json_keeps_characters_outside_latin1()
{
  pf_esign_round_trip( 525252 );
}

// Routines take their literals' collation from the connection that loads them; a load over a unicode_ci
// connection still checks a signer's decision.
function test_esign_decision_check_works_when_the_routines_were_loaded_over_a_unicode_ci_connection()
{
  $file = cfg( 'sqldir' ) . '/us3_autoflow_procs.sql';
  $tmp  = tempnam( sys_get_temp_dir(), 'us3cl' );
  file_put_contents( $tmp, "SET collation_connection = utf8mb4_unicode_ci;\n" . file_get_contents( $file ) );
  try
  {
    mysql_cli( '--default-character-set=utf8mb4 ' . cfg( 'db' ), $tmp );
    pf_esign_round_trip( 525253 );
  }
  finally
  {
    unlink( $tmp );
    // As load_instance loads them
    mysql_cli( cfg( 'db' ), $file );
  }
}

// A review record with characters outside latin1, through the administrator and signer updates.
function pf_esign_round_trip( $autoflow )
{
  $db = connect();
  $db->set_charset( 'utf8mb4' );
  $text  = "{\"comment\":\"\u{65E5}\u{672C} \u{1F600} \u{00E4}\"}";
  $ops   = '["3. Analyst, Two"]';
  $queue = json_encode( array( 'to_sign' => array( '3. Analyst, Two' ), 'signed' => array() ) );
  // The role lists are label lists; the free-text columns carry the characters
  $r = call_proc( $db, 'new_gmp_review_record', 'admin', array( $autoflow, 'pf-utf8', $ops, '[]', '[]', $text, $text ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'new record' );
  $id = (int) q1( $db, "SELECT ID FROM autoflowGMPReportEsign WHERE autoflowID = $autoflow" );
  $r = call_proc( $db, 'update_gmp_review_record_by_admin', 'admin', array( $id, $autoflow, $ops, '[]', '[]', $text, $queue, $text ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'admin update' );
  assert_eq( array( $text, $text ), array_values( q( $db, "SELECT smeListJson, createUpdateLogJson FROM autoflowGMPReportEsign WHERE ID = $id" )[0] ), 'admin update' );
  $signed = json_encode( array( 'to_sign' => array(),
                                'signed' => array( array( '3. Analyst, Two' => array( 'Comment' => "\u{65E5}\u{672C} \u{1F600} \u{00E4}", 'Decision' => 'Approve', 'timeDate' => '2026-01-01 00:00:00' ) ) ) ),
                         JSON_UNESCAPED_UNICODE );
  $r = call_proc( $db, 'update_gmp_review_record_by_esigner', 'analyst2', array( $id, $autoflow, $signed, 'YES' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'signer update' );
  assert_eq( json_decode( $signed, true ), json_decode( q1( $db, "SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = $id" ), true ), 'signer update' );
  return $id;
}

// A signed comment changed only by case, an accent or a trailing space is still a changed signature.
function test_esign_evidence_refuses_a_signed_comment_changed_only_by_case_accent_or_spacing()
{
  $id   = pf_esign_round_trip( 525254 );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->set_charset( 'utf8mb4' );
  $orig = q1( $root, "SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = $id" );
  foreach ( array( "\u{65E5}\u{672C} \u{1F600} \u{00C4}", "\u{65E5}\u{672C} \u{1F600} a", "\u{65E5}\u{672C} \u{1F600} \u{00E4} " ) as $comment )
  {
    $j = json_decode( $orig, true );
    $j['signed'][0]['3. Analyst, Two']['Comment'] = $comment;
    $refused = false;
    try
    {
      $root->query( 'UPDATE autoflowGMPReportEsign SET eSignStatusJson = '
                    . sql_literal( $root, json_encode( $j, JSON_UNESCAPED_UNICODE ) ) . " WHERE ID = $id" );
    }
    catch ( mysqli_sql_exception $e )
    {
      $refused = strpos( $e->getMessage(), 'a signature cannot be changed' ) !== false;
    }
    assert_true( $refused, "comment changed to '$comment'" );
  }
  assert_eq( json_decode( $orig, true ), json_decode( q1( $root, "SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = $id" ), true ), 'record unchanged' );
}

// Makes real experiments 1 and 2 owned by the first analyst, replacing any rows an earlier test left there.
function pf_real_experiments_1_and_2()
{
  $app = connect( 'app' );
  // A source row outside IDs 1 and 2, which are about to be replaced.
  do
  {
    list( $status, $src ) = new_experiment_call( connect(), 'analyst', 'pf-id1-src-' . uniqid(), 2 );
    assert_eq( config_code( 'OK' ), $status, 'source experiment' );
  }
  while ( $src <= 2 );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 1, 2 ) as $id )
  {
    $app->query( "DELETE FROM experiment WHERE experimentID = $id" );
    $app->query( "DELETE FROM experimentPerson WHERE experimentID = $id" );
    $app->query( "INSERT INTO experiment ( experimentID, projectID, runID, labID, instrumentID, operatorID, experimentGUID, type, runType, runTemp, label, comment, centrifugeProtocol, dateBegin )
                  SELECT $id, projectID, CONCAT( 'pf-id$id-', UUID() ), labID, instrumentID, operatorID, UUID(), type, runType, runTemp, label, comment, centrifugeProtocol, dateBegin
                  FROM experiment WHERE experimentID = $src" );
    $app->query( "INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( $id, 2 )" );
  }
  $app->query( 'SET FOREIGN_KEY_CHECKS = 1' );
}

function pf_timestate_status( $db, $who, $exp )
{
  $r = call_proc( $db, 'new_timestate', $who, array( $exp, 'pf.tmst', '<x/>' ) );
  return (int) $r[0][0]['status'];
}

function test_real_experiments_1_and_2_get_identical_ownership_checks()
{
  $db = connect();
  pf_real_experiments_1_and_2();
  foreach ( array( 1, 2 ) as $exp )
  {
    assert_eq( config_code( 'NOTPERMITTED' ), pf_timestate_status( $db, 'analyst2', $exp ), "experiment $exp by a non-owner" );
    assert_eq( config_code( 'OK' ), pf_timestate_status( $db, 'analyst', $exp ), "experiment $exp by the owner" );
    assert_eq( config_code( 'OK' ), pf_timestate_status( $db, 'admin', $exp ), "experiment $exp by an administrator" );
  }
}

function test_an_absent_experiment_1_is_an_ordinary_missing_record()
{
  $db  = connect();
  $app = connect( 'app' );
  pf_real_experiments_1_and_2();
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $app->query( 'DELETE FROM timestate WHERE experimentID = 1' );
  $app->query( 'DELETE FROM experiment WHERE experimentID = 1' );
  $app->query( 'DELETE FROM experimentPerson WHERE experimentID = 1' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  foreach ( array( 'analyst', 'analyst2', 'admin' ) as $who )
    assert_eq( config_code( 'NO_EXPERIMENT' ), pf_timestate_status( $db, $who, 1 ), "absent experiment 1 for $who" );
  assert_eq( 0, (int) q1( $app, 'SELECT COUNT(*) FROM timestate WHERE experimentID = 1' ), 'nothing written against experiment 1' );
}

function test_a_solution_is_created_without_any_experiment()
{
  $db  = connect();
  $app = connect( 'app' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $app->query( 'DELETE FROM experiment WHERE experimentID IN ( 1, 2 )' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  // The experiment and channel arguments are accepted and unused; 1 is what older desktops send.
  foreach ( array( 1, 0 ) as $exp )
  {
    $guid = uuid();
    $r    = call_proc( $db, 'new_solution', 'analyst', array( $guid, "pf-solution-$exp", 0.72, 20.0, '', $exp, 1, 2 ) );
    assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], "new_solution with experiment argument $exp" );
    assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM solution WHERE solutionGUID = '$guid'" ), 'solution row created' );
  }
}
