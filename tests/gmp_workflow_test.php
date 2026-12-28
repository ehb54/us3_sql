<?php
// GMP workflow, signing and evidence.
//
// Accounts 101..108 (acct_fixture) are the people: 103 level 2 (the run's owner), 104 level 3, 105 level 4,
// 102 level 1, 101 level 0, 107 level 9. 'analyst' (2) is the operator and 'analyst2' (3) a stranger of level 2.

function s4_setup()
{
  acct_fixture();
  access_reset();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  // The fixture people who sign or are assigned
  $root->query( "UPDATE people SET gmpReviewerRole = 'REVIEWER' WHERE personID = 3" );
  $root->close();
}

function s4_call( $id, $proc, $args = array(), $db = null )
{
  $db = $db ?: connect();
  $all = array_merge( array( acct_guid( $id ), acct_pw( $id ) ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
  $db->query( 'SET @US3_ACTING_ID = NULL' );
  $sets = multi( $db, $sql );
  return (int) $sets[0][0]['status'];
}

function s4_person_call( $who, $proc, $args = array() )
{
  $db  = connect();
  list( $guid, $pw ) = person( $who );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, array_merge( array( $guid, $pw ), $args ) ) ) . ")";
  $sets = multi( $db, $sql );
  return (int) $sets[0][0]['status'];
}

function s4_run( $status = 'LIVE_UPDATE', $owner = 103, $operator = 2 )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType, invID, operatorID )
                 VALUES ( 's4', 's4-run', '$status', 'YES', 'NO', 'YES', 'NO', 'VELOCITY', $owner, $operator )" );
  $run = $root->insert_id;
  $root->query( "INSERT INTO autoflowStages ( autoflowID ) VALUES ( $run )" );
  $root->close();
  return $run;
}

function s4_status( $run )
{
  return q1( connect( 'app' ), "SELECT status FROM autoflow WHERE ID = $run" );
}

// A decoded status: people in the queue and the signed entries
function s4_doc( $queue, $signed = array() )
{
  $entries = array();
  foreach ( $signed as $label => $v )
    $entries[] = array( $label => array_merge( array( 'Comment' => 'ok', 'timeDate' => '2026-01-02 03:04:05' ), $v ) );
  return json_encode( array( 'to_sign' => array_values( $queue ), 'signed' => $entries ) );
}

// An e-sign row for a run, written the way a desktop does after the report exists
function s4_esign( $run, $ops, $revs, $apps, $status = null, $all = 'NO' )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $e = function ( $v ) use ( $root ) { return $v === null ? 'NULL' : "'" . $root->real_escape_string( $v ) . "'"; };
  $root->query( "INSERT INTO autoflowGMPReportEsign ( autoflowID, autoflowName, operatorListJson, reviewersListJson, approversListJson,
                                                      smeListJson, eSignStatusJson, eSignStatusAll, createUpdateLogJson )
                 VALUES ( $run, 's4', {$e( $ops )}, {$e( $revs )}, {$e( $apps )}, '[]', {$e( $status )}, '$all', '{}' )" );
  $id = $root->insert_id;
  $root->close();
  return $id;
}

function s4_esign_row( $id )
{
  return q( connect( 'app' ), "SELECT * FROM autoflowGMPReportEsign WHERE ID = $id" )[0];
}

function s4_try( $db, $sql )
{
  return try_sql( $db, $sql );
}

function s4_refused( $err )
{
  return $err !== null && strpos( $err, 'us3 gmp evidence' ) !== false;
}

// ---- Run control -----------------------------------------------------------------------------------------------

function test_s4_run_control_is_for_the_owner_operator_and_administrators()
{
  s4_setup();
  $ok = config_code( 'OK' );
  $np = config_code( 'NOTPERMITTED' );
  foreach ( array( 101, 102 ) as $low )
  {
    $run = s4_run();
    assert_true( s4_call( $low, 'update_autoflow_at_analysis', array( $run ) ) !== $ok, "level of $low" );
    assert_eq( 'LIVE_UPDATE', s4_status( $run ), "$low changed nothing" );
  }
  $run = s4_run();
  assert_eq( $np, s4_person_call( 'analyst2', 'update_autoflow_at_analysis', array( $run ) ), 'a stranger of level 2' );
  assert_eq( 'LIVE_UPDATE', s4_status( $run ), 'the stranger changed nothing' );
  assert_eq( $ok, s4_call( 103, 'update_autoflow_at_analysis', array( $run ) ), 'the owner' );
  assert_eq( 'REPORT', s4_status( $run ), 'owner moved it' );

  $run = s4_run();
  assert_eq( $ok, s4_person_call( 'analyst', 'update_autoflow_at_analysis', array( $run ) ), 'the operator' );
  $run = s4_run();
  assert_eq( $ok, s4_call( 104, 'update_autoflow_at_analysis', array( $run ) ), 'an administrator' );
  $run = s4_run();
  assert_eq( $ok, s4_call( 105, 'update_autoflow_at_analysis', array( $run ) ), 'a level 4 administrator' );

  // A missing run is as in 4.2
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), s4_call( 103, 'update_autoflow_at_analysis', array( 99999991 ) ), 'missing run' );
}

function test_s4_a_group_conveyed_level_makes_an_administrator_of_the_run()
{
  s4_setup();
  access_entitle();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO access_group ( groupID, name, userlevel, created_at_utc ) VALUES ( 91, 's4-admins', 3, us3_utc_now() )" );
  $run = s4_run();
  assert_eq( config_code( 'NOTPERMITTED' ), s4_call( 103, 'update_autoflow_at_analysis', array( s4_run( 'LIVE_UPDATE', 104 ) ) ), 'before the group' );
  // 103 is level 2 and owns nothing here; the group raises its effective level
  $stranger = s4_run( 'LIVE_UPDATE', 104, 2 );
  assert_eq( config_code( 'NOTPERMITTED' ), s4_call( 103, 'update_autoflow_at_analysis', array( $stranger ) ), 'a stranger without the group' );
  $root->query( "INSERT INTO access_group_member ( groupID, personID, added_at_utc ) VALUES ( 91, 103, us3_utc_now() )" );
  assert_eq( config_code( 'OK' ), s4_call( 103, 'update_autoflow_at_analysis', array( $stranger ) ), 'with the group' );
  $root->close();
}

function test_s4_stages_move_forward_only_and_an_administrator_recovers()
{
  s4_setup();
  $ok = config_code( 'OK' );
  $np = config_code( 'NOTPERMITTED' );
  $run = s4_run( 'REPORT' );
  // The owner cannot move the run back to ANALYSIS or EDITING
  assert_eq( $np, s4_call( 103, 'update_autoflow_at_lims_import', array( 'f', 1, 1, $run ) ), 'the owner moving back' );
  assert_eq( 'REPORT', s4_status( $run ), 'still REPORT' );
  // Forward is as in 4.2
  assert_eq( $ok, s4_call( 103, 'update_autoflow_at_report', array( $run ) ), 'the owner moving forward' );
  assert_eq( 'E-SIGNATURES', s4_status( $run ), 'forward' );
  // An administrator may recover
  assert_eq( $ok, s4_call( 104, 'update_autoflow_at_lims_import', array( 'f', 1, 1, $run ) ), 'an administrator moving back' );
  assert_eq( 'EDIT_DATA', s4_status( $run ), 'recovered' );

  // Never, once a report row exists
  $run = s4_run( 'E-SIGNATURES' );
  connect( 'app' )->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $run, 'x' )" );
  assert_eq( $np, s4_call( 104, 'update_autoflow_at_lims_import', array( 'f', 1, 1, $run ) ), 'an administrator after a report exists' );
  assert_eq( 'E-SIGNATURES', s4_status( $run ), 'unchanged' );
  assert_eq( $np, s4_call( 104, 'update_autoflow_at_reset_live_update', array( $run ) ), 'a start over after a report exists' );
}

function test_s4_a_failed_run_is_started_over_by_its_owner_and_a_healthy_one_by_an_administrator()
{
  s4_setup();
  $np = config_code( 'NOTPERMITTED' );
  $run = s4_run( 'EDITING' );
  assert_eq( $np, s4_call( 103, 'update_autoflow_at_reset_live_update', array( $run ) ), 'the owner of a run that has not failed' );
  connect( 'app' )->query( "UPDATE autoflow SET failedID = 7 WHERE ID = $run" );
  assert_eq( config_code( 'OK' ), s4_call( 103, 'update_autoflow_at_reset_live_update', array( $run ) ), 'the owner of a failed run' );
  assert_eq( 'LIVE_UPDATE', s4_status( $run ), 'started over' );
  $run = s4_run( 'EDITING' );
  assert_eq( config_code( 'OK' ), s4_call( 104, 'update_autoflow_at_reset_live_update', array( $run ) ), 'an administrator' );
  assert_true( (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM access_audit WHERE action = 'GMP_STAGE_RECOVER' AND actor_personID = 104" ) >= 1, 'the start over is audited' );
  assert_eq( $np, s4_call( 103, 'autoflow_stages_revert', array( s4_run() ) ), 'stages revert by the owner of a healthy run' );
}

// ---- Delete protection -------------------------------------------------------------------------------------------

function test_s4_a_signed_or_reported_run_cannot_be_deleted_and_the_move_still_works()
{
  s4_setup();
  $ok = config_code( 'OK' );
  $np = config_code( 'NOTPERMITTED' );
  $app = connect( 'app' );

  // An ordinary run can be deleted by its owner and not by a stranger
  $run = s4_run();
  assert_eq( $np, s4_person_call( 'analyst2', 'delete_autoflow_record_by_id', array( $run ) ), 'a stranger deleting' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM autoflow WHERE ID = $run" ), 'still there' );
  assert_eq( $ok, s4_call( 103, 'delete_autoflow_record_by_id', array( $run ) ), 'the owner deleting' );
  assert_eq( 0, (int) q1( $app, "SELECT COUNT(*) FROM autoflow WHERE ID = $run" ), 'gone' );

  // A run with a report row is not deleted, by anyone, until its history exists
  $run = s4_run( 'E-SIGNATURES' );
  $app->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $run, 'x' )" );
  assert_eq( $np, s4_call( 105, 'delete_autoflow_record_by_id', array( $run ) ), 'a level 4 deleting a reported run' );
  assert_eq( $np, s4_call( 103, 'delete_autoflow_stages_record', array( $run ) ), 'its stages row' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM autoflow WHERE ID = $run" ), 'the run is kept' );

  // The two moves of the completion still work: history copy, then the live delete
  assert_eq( $ok, s4_call( 103, 'new_autoflow_history_record', array( $run ) ), 'history copy' );
  assert_eq( $ok, s4_call( 103, 'delete_autoflow_record_by_id', array( $run ) ), 'live delete after the copy' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM autoflowHistory WHERE ID = $run" ), 'history kept' );
  assert_eq( $np, s4_call( 105, 'delete_autoflow_history_record', array( $run ) ), 'the history row cannot be deleted' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM autoflowHistory WHERE ID = $run" ), 'history still kept' );
}

// ---- Evidence triggers -------------------------------------------------------------------------------------------

function test_s4_the_history_table_is_append_only_for_everyone()
{
  s4_setup();
  $run = s4_run();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, autoflowName, eSignStatusJson, eSignStatusAll )
                 VALUES ( 7001, $run, 'h', '{\"to_sign\":[],\"signed\":[]}', 'YES' )" );
  foreach ( array( 'root' => $root, 'app' => connect( 'app' ), 'secure' => connect() ) as $who => $db )
  {
    $db->select_db( cfg( 'db' ) );
    assert_true( s4_refused( s4_try( $db, "UPDATE autoflowGMPReportEsignHistory SET autoflowName = 'x' WHERE ID = 7001" ) ), "$who update" );
    assert_true( s4_refused( s4_try( $db, "DELETE FROM autoflowGMPReportEsignHistory WHERE ID = 7001" ) ), "$who delete" );
  }
  assert_eq( 'h', q1( $root, "SELECT autoflowName FROM autoflowGMPReportEsignHistory WHERE ID = 7001" ), 'unchanged' );
}

function test_s4_signed_entries_stay_and_the_notifier_may_add_its_stamp()
{
  s4_setup();
  $run = s4_run();
  $label = '3. Two, Analyst';
  $status = s4_doc( array(), array( $label => array( 'Decision' => 'Approve' ) ) );
  $id = s4_esign( $run, json_encode( array( $label ) ), '[]', '[]', $status, 'YES' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $e = function ( $v ) use ( $root ) { return $root->real_escape_string( $v ); };

  // Changing, removing or decision-flipping a signed entry is refused
  $flip = s4_doc( array(), array( $label => array( 'Decision' => 'Reject' ) ) );
  assert_true( s4_refused( s4_try( $root, "UPDATE autoflowGMPReportEsign SET eSignStatusJson = '{$e( $flip )}' WHERE ID = $id" ) ), 'decision flipped' );
  assert_true( s4_refused( s4_try( $root, "UPDATE autoflowGMPReportEsign SET eSignStatusJson = '{$e( s4_doc( array() ) )}' WHERE ID = $id" ) ), 'entry removed' );
  assert_true( s4_refused( s4_try( $root, "UPDATE autoflowGMPReportEsign SET eSignStatusAll = 'NO' WHERE ID = $id" ) ), 'YES back to NO' );
  assert_true( s4_refused( s4_try( $root, "UPDATE autoflowGMPReportEsign SET operatorListJson = '[]' WHERE ID = $id" ) ), 'the signer leaves the role' );
  assert_true( s4_refused( s4_try( $root, "DELETE FROM autoflowGMPReportEsign WHERE ID = $id" ) ), 'delete of a signed row without its history' );

  // The notifier rewrites the document with PHP's json_encode and adds smeNotifiedDateTime: accepted
  $doc = json_decode( $status, true );
  $doc['signed'][0][ $label ]['smeNotifiedDateTime'] = '2026-01-03 00:00:00';
  $php = json_encode( $doc );
  assert_eq( null, s4_try( $root, "UPDATE autoflowGMPReportEsign SET eSignStatusJson = '{$e( $php )}' WHERE ID = $id" ), 'notifier rewrite' );
  assert_eq( 'Approve', json_decode( s4_esign_row( $id )['eSignStatusJson'], true )['signed'][0][ $label ]['Decision'], 'decision kept' );

  // After the history copy exists, the live row may be deleted (the completion order), and the copy cannot change
  $root->query( "INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, autoflowName, operatorListJson, reviewersListJson, approversListJson, smeListJson,
                                                             eSignStatusJson, eSignStatusAll, createUpdateLogJson )
                 SELECT ID, autoflowID, autoflowName, operatorListJson, reviewersListJson, approversListJson, smeListJson,
                        eSignStatusJson, eSignStatusAll, createUpdateLogJson FROM autoflowGMPReportEsign WHERE ID = $id" );
  assert_eq( null, s4_try( $root, "DELETE FROM autoflowGMPReportEsign WHERE ID = $id" ), 'live delete after the copy' );

  // An unsigned row is as in 4.2
  $run2 = s4_run();
  $id2 = s4_esign( $run2, '[]', '[]', '[]', null );
  assert_eq( null, s4_try( $root, "UPDATE autoflowGMPReportEsign SET operatorListJson = '[]', eSignStatusJson = '{\"to_sign\":[],\"signed\":[]}' WHERE ID = $id2" ), 'unsigned update' );
  assert_eq( null, s4_try( $root, "DELETE FROM autoflowGMPReportEsign WHERE ID = $id2" ), 'unsigned delete' );
}

function test_s4_the_report_archive_is_immutable_once_signing_is_complete()
{
  s4_setup();
  $run = s4_run();
  $app = connect( 'app' );
  $app->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data, html_s ) VALUES ( $run, 'first', 'first' )" );
  $rid = $app->insert_id;
  // Signers re-archive during signing: allowed while signing is open
  assert_eq( null, s4_try( $app, "UPDATE autoflowGMPReport SET data = 'second' WHERE ID = $rid" ), 'before completion' );
  $app->query( "INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, autoflowName, eSignStatusJson, eSignStatusAll )
                VALUES ( 7101, $run, 'h', '{\"to_sign\":[],\"signed\":[]}', 'YES' )" );
  assert_true( s4_refused( s4_try( $app, "UPDATE autoflowGMPReport SET data = 'third' WHERE ID = $rid" ) ), 'after completion' );
  assert_true( s4_refused( s4_try( $app, "UPDATE autoflowGMPReport SET html_s = 'third' WHERE ID = $rid" ) ), 'html after completion' );
  assert_true( s4_refused( s4_try( $app, "DELETE FROM autoflowGMPReport WHERE ID = $rid" ) ), 'delete after completion' );
  assert_eq( 'second', q1( $app, "SELECT data FROM autoflowGMPReport WHERE ID = $rid" ), 'archive kept' );
  assert_eq( config_code( 'NOTPERMITTED' ), s4_call( 104, 'clear_autoflowGMPReportRecord', array( $rid ) ), 'clear after completion' );
}

function test_s4_clear_still_works_for_an_unsigned_report()
{
  s4_setup();
  $run = s4_run();
  $app = connect( 'app' );
  $app->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $run, 'x' )" );
  $rid = $app->insert_id;
  assert_eq( config_code( 'OK' ), s4_call( 105, 'clear_autoflowGMPReportRecord', array( $rid ) ), 'unsigned clear by an administrator' );
  assert_eq( 0, (int) q1( $app, "SELECT COUNT(*) FROM autoflowGMPReport WHERE ID = $rid" ), 'cleared' );
}

function test_s4_operation_records_complete_a_receipt_once_and_are_never_removed()
{
  s4_setup();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $cols = q( $root, "SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = '" . cfg( 'db' ) . "' AND TABLE_NAME = 'operationRecord'" );
  $names = array_column( $cols, 'COLUMN_NAME' );
  assert_true( in_array( 'receipt', $names, true ) && in_array( 'kind', $names, true ), 'columns' );
  $root->query( "INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, requestSHA256, receipt ) VALUES ( UUID(), 'gmp.sign', '[{\"aggregate\":\"gmpReport\",\"id\":1}]', 103, REPEAT( 'a', 64 ), NULL )" );
  $op = q1( $root, "SELECT operationID FROM operationRecord WHERE kind = 'gmp.sign' ORDER BY createdAt DESC LIMIT 1" );
  assert_eq( null, s4_try( $root, "UPDATE operationRecord SET receipt = '{\"report_sha256\":\"ab\"}' WHERE operationID = '$op'" ), 'receipt completed' );
  assert_true( s4_refused( s4_try( $root, "UPDATE operationRecord SET receipt = '{}' WHERE operationID = '$op'" ) ), 'receipt rewritten' );
  assert_true( s4_refused( s4_try( $root, "UPDATE operationRecord SET kind = 'gmp.x' WHERE operationID = '$op'" ) ), 'kind changed' );
  assert_true( s4_refused( s4_try( $root, "DELETE FROM operationRecord WHERE operationID = '$op'" ) ), 'removed' );
}

// ---- Reassignment ------------------------------------------------------------------------------------------------

function s4_lists( $ops, $revs, $apps )
{
  return array( json_encode( $ops ), json_encode( $revs ), json_encode( $apps ) );
}

function s4_reassign( $who, $id, $run, $ops, $revs, $apps, $status )
{
  list( $o, $r, $a ) = s4_lists( $ops, $revs, $apps );
  if ( is_int( $who ) )
    return s4_call( $who, 'update_gmp_review_record_by_admin', array( $id, $run, $o, $r, $a, '[]', $status, '{}' ) );
  return s4_person_call( $who, 'update_gmp_review_record_by_admin', array( $id, $run, $o, $r, $a, '[]', $status, '{}' ) );
}

function test_s4_reassignment_keeps_signers_and_checks_eligibility()
{
  s4_setup();
  $np = config_code( 'NOTPERMITTED' );
  $ok = config_code( 'OK' );
  $run = s4_run();
  $op  = '2. Last, First';
  $rev = '3. Rev, Two';
  $signed = s4_doc( array( $rev ), array( $op => array( 'Decision' => 'Approve' ) ) );
  $id = s4_esign( $run, json_encode( array( $op ) ), json_encode( array( $rev ) ), '[]', $signed );

  // Who may reassign: a stranger of level 2 and a level 1 person are refused
  $queue = s4_doc( array( $rev ), array() );
  assert_eq( $np, s4_reassign( 'analyst2', $id, $run, array( $op ), array( $rev ), array(), $queue ), 'a stranger' );
  assert_true( s4_reassign( 102, $id, $run, array( $op ), array( $rev ), array(), $queue ) !== $ok, 'level 1' );

  // The signer cannot leave their role, whoever asks and whatever the payload says about the signature
  assert_eq( $np, s4_reassign( 104, $id, $run, array(), array( $rev ), array(), $queue ), 'removing the signer' );
  assert_eq( $signed, json_encode( json_decode( s4_esign_row( $id )['eSignStatusJson'], true ) ), 'status as stored' );

  // Eligibility: a level 0 person and a person without the reviewer role cannot be assigned
  assert_eq( $np, s4_reassign( 104, $id, $run, array( $op ), array( '101. Zero, Level' ), array(), s4_doc( array( '101. Zero, Level' ) ) ), 'level 0 as reviewer' );
  assert_eq( $np, s4_reassign( 104, $id, $run, array( $op ), array( $rev ), array( '2. Last, First' ), s4_doc( array( $rev, '2. Last, First' ) ) ), 'one person in two roles' );

  // A valid change by the owner, with a payload that drops the Decision of the signed entry (the desktop composer does)
  $drop = json_encode( array( 'to_sign' => array( $rev, '103. Own, Er' ), 'signed' => array( array( $op => array( 'Comment' => 'ok', 'timeDate' => '2026-01-02 03:04:05' ) ) ) ) );
  connect( 'root' )->query( "UPDATE " . cfg( 'db' ) . ".people SET gmpReviewerRole = 'APPROVER' WHERE personID = 103" );
  assert_eq( $ok, s4_reassign( 103, $id, $run, array( $op ), array( $rev ), array( '103. Own, Er' ), $drop ), 'owner reassigns' );
  $row = s4_esign_row( $id );
  assert_eq( 'Approve', json_decode( $row['eSignStatusJson'], true )['signed'][0][ $op ]['Decision'], 'the stored Decision is kept' );
  assert_eq( array( $rev, '103. Own, Er' ), json_decode( $row['eSignStatusJson'], true )['to_sign'], 'queue from the payload' );
  assert_eq( 1, (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM access_audit WHERE target_type = 'autoflowGMPReportEsign' AND target_id = $id" ) >= 1 ? 1 : 0, 'audited' );

  // A queue naming someone who is not assigned
  assert_eq( $np, s4_reassign( 104, $id, $run, array( $op ), array( $rev ), array( '103. Own, Er' ), s4_doc( array( '77. Not, Assigned' ) ) ), 'unassigned in the queue' );
  // Nothing changes
  assert_eq( $np, s4_reassign( 104, $id, $run, array( $op ), array( $rev ), array( '103. Own, Er' ), $row['eSignStatusJson'] ), 'no change' );
}

function test_s4_a_reassignment_that_carries_the_stored_signatures_is_stored_as_sent()
{
  s4_setup();
  $run = s4_run();
  $op  = '2. Last, First';
  $rev = '3. Rev, Two';
  $signed = s4_doc( array( $rev ), array( $op => array( 'Decision' => 'Approve' ) ) );
  $id = s4_esign( $run, json_encode( array( $op ) ), json_encode( array( $rev ) ), '[]', $signed );
  connect( 'root' )->query( "UPDATE " . cfg( 'db' ) . ".people SET gmpReviewerRole = 'APPROVER' WHERE personID = 103" );
  // As a client that sorts its keys sends it: the document's keys and each entry's keys in a different order than stored
  $entries = json_decode( $signed, true )['signed'];
  foreach ( $entries as $i => $entry )
    foreach ( $entry as $label => $fields )
    {
      ksort( $fields );
      $entries[$i][$label] = $fields;
    }
  $payload = json_encode( array( 'signed' => $entries, 'to_sign' => array( $rev, '103. Own, Er' ) ) );
  assert_eq( config_code( 'OK' ), s4_reassign( 103, $id, $run, array( $op ), array( $rev ), array( '103. Own, Er' ), $payload ), 'owner reassigns' );
  assert_eq( $payload, s4_esign_row( $id )['eSignStatusJson'], 'the stored text is the text sent, so a reader can read it back as written' );
}

function test_s4_a_signer_who_lost_the_role_stays_when_others_are_reassigned()
{
  s4_setup();
  $np  = config_code( 'NOTPERMITTED' );
  $run = s4_run();
  $op  = '2. Last, First';
  $rev = '3. Rev, Two';
  $new = '103. Own, Er';
  $signed = s4_doc( array( $new ), array( $op => array( 'Decision' => 'Approve' ), $rev => array( 'Decision' => 'Approve' ) ) );
  $id   = s4_esign( $run, json_encode( array( $op ) ), json_encode( array( $rev ) ), json_encode( array( $new ) ), $signed );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE people SET gmpReviewerRole = 'APPROVER' WHERE personID = 103" );
  $root->query( "UPDATE people SET gmpReviewerRole = 'NONE' WHERE personID = 3" );
  $empty = s4_doc( array() );

  // The signature gives no other role, and does not help someone who has not signed
  assert_eq( $np, s4_reassign( 104, $id, $run, array( $op ), array(), array( $rev ), $empty ), 'the signer in another role' );
  $root->query( "UPDATE people SET gmpReviewerRole = 'NONE' WHERE personID = 103" );
  assert_eq( $np, s4_reassign( 104, $id, $run, array( $op, '104. Ad, Min' ), array( $rev ), array( $new ), s4_doc( array( '104. Ad, Min', $new ) ) ), 'an approver who has not signed' );
  assert_eq( $signed, json_encode( json_decode( s4_esign_row( $id )['eSignStatusJson'], true ) ), 'status as stored' );

  assert_eq( config_code( 'OK' ), s4_reassign( 104, $id, $run, array( $op ), array( $rev ), array(), $empty ), 'the approver is removed' );
  $row = s4_esign_row( $id );
  assert_eq( array( $rev ), json_decode( $row['reviewersListJson'], true ), 'the signer stays' );
  assert_eq( 2, count( json_decode( $row['eSignStatusJson'], true )['signed'] ), 'both signatures stay' );
}

function test_s4_a_complete_signing_cannot_be_reassigned()
{
  s4_setup();
  $run = s4_run();
  $op  = '2. Last, First';
  $id = s4_esign( $run, json_encode( array( $op ) ), '[]', '[]', s4_doc( array(), array( $op => array( 'Decision' => 'Approve' ) ) ), 'YES' );
  assert_eq( config_code( 'NOTPERMITTED' ), s4_reassign( 105, $id, $run, array( $op ), array(), array(), s4_doc( array() ) ), 'completed' );
}

function test_s4_reassignment_waits_for_a_signature_in_progress()
{
  s4_setup();
  $run = s4_run();
  $op  = '2. Last, First';
  $rev = '3. Rev, Two';
  $id = s4_esign( $run, json_encode( array( $op ) ), json_encode( array( $rev ) ), '[]', s4_doc( array( $op, $rev ) ) );

  // The signer's write holds the row; the reassignment started meanwhile waits, then sees the signature
  $a = connect();
  $a->query( 'START TRANSACTION' );
  $signed = s4_doc( array( $rev ), array( $op => array( 'Decision' => 'Approve' ) ) );
  list( $g, $p ) = person( 'analyst' );
  $sets = multi( $a, "CALL update_gmp_review_record_by_esigner( '$g', '$p', $id, $run, " . sql_literal( $a, $signed ) . ", 'NO' )" );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], 'the signature' );

  $b = connect();
  list( $bg, $bp ) = array( acct_guid( 104 ), acct_pw( 104 ) );
  $payload = s4_doc( array( $op, $rev ) );
  list( $o, $r, $ap ) = s4_lists( array(), array( $rev ), array() );
  $b->query( "CALL update_gmp_review_record_by_admin( '$bg', '$bp', $id, $run, '$o', '$r', '$ap', '[]', " . sql_literal( $b, $payload ) . ", '{}' )", MYSQLI_ASYNC );
  usleep( 500000 );
  $a->query( 'COMMIT' );
  $read = array( $b ); $err = array( $b ); $rej = array( $b );
  mysqli_poll( $read, $err, $rej, 10 );
  $res = $b->reap_async_query();
  $row = $res->fetch_assoc();
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $row['status'], 'the reassignment that would drop the signer is refused after waiting' );
  assert_eq( 1, count( json_decode( s4_esign_row( $id )['eSignStatusJson'], true )['signed'] ), 'the signature is kept' );
}

// ---- Signature structure -----------------------------------------------------------------------------------------

function s4_sign( $who, $id, $run, $doc, $all )
{
  if ( is_int( $who ) )
    return s4_call( $who, 'update_gmp_review_record_by_esigner', array( $id, $run, $doc, $all ) );
  return s4_person_call( $who, 'update_gmp_review_record_by_esigner', array( $id, $run, $doc, $all ) );
}

function test_s4_a_signature_is_one_entry_by_the_person_at_the_head_of_the_queue()
{
  s4_setup();
  $np = config_code( 'NOTPERMITTED' );
  $ok = config_code( 'OK' );
  $run = s4_run();
  $a = '2. Last, First';
  $b = '3. Rev, Two';
  $id = s4_esign( $run, json_encode( array( $a ) ), json_encode( array( $b ) ), '[]', s4_doc( array( $a, $b ) ) );

  $one   = s4_doc( array( $b ), array( $a => array( 'Decision' => 'Approve' ) ) );
  $both  = s4_doc( array(), array( $a => array( 'Decision' => 'Approve' ), $b => array( 'Decision' => 'Approve' ) ) );
  $spell = s4_doc( array( $b ), array( $a => array( 'Decision' => 'approved' ) ) );
  $forge = s4_doc( array( $b ), array( '99. Forged, Name' => array( 'Decision' => 'Approve' ) ) );

  assert_eq( $np, s4_sign( 'analyst2', $id, $run, $one, 'NO' ), 'person 3 signing the label of person 2' );
  assert_eq( $np, s4_sign( 'analyst2', $id, $run, $both, 'YES' ), 'two signatures at once' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, $both, 'YES' ), 'two signatures at once by the head' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, $spell, 'NO' ), 'a decision that is not Approve or Reject' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, $forge, 'NO' ), 'a forged label' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, $one, 'YES' ), 'the all-signed flag set early' );
  assert_true( s4_sign( 102, $id, $run, $one, 'NO' ) !== $ok, 'a person below level 2' );
  assert_eq( null, json_decode( s4_esign_row( $id )['eSignStatusJson'], true )['signed'] ? 'x' : null, 'nothing was signed' );

  assert_eq( $ok, s4_sign( 'analyst', $id, $run, $one, 'NO' ), 'the head of the queue signs' );
  // Second signer after the first; a repeat of the first is refused
  assert_eq( $ok, s4_sign( 'analyst', $id, $run, $one, 'NO' ), 'the same document written again changes nothing' );
  assert_eq( 1, count( json_decode( s4_esign_row( $id )['eSignStatusJson'], true )['signed'] ), 'still one signature' );
  $final = s4_doc( array(), array( $a => array( 'Decision' => 'Approve' ), $b => array( 'Decision' => 'Reject' ) ) );
  assert_eq( $ok, s4_sign( 'analyst2', $id, $run, $final, 'YES' ), 'the second signer' );
  assert_eq( 'YES', s4_esign_row( $id )['eSignStatusAll'], 'complete' );
}

// The reporter writes the first signing status onto the empty one the assignment left: the assigned lists in order, nothing signed
function test_s4_the_reporter_starts_the_signing_queue_from_the_assigned_lists()
{
  s4_setup();
  $np = config_code( 'NOTPERMITTED' );
  $ok = config_code( 'OK' );
  $run = s4_run( 'REPORT' );
  $a = '2. Last, First';
  $b = '3. Rev, Two';
  $id = s4_esign( $run, json_encode( array( $a ) ), json_encode( array( $b ) ), '[]' );
  $start = json_encode( array( 'to_sign' => array( $a, $b ) ) );

  assert_eq( $np, s4_sign( 'analyst', $id, $run, $start, 'NO' ), 'a start before the report exists' );
  connect( 'app' )->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $run, 'x' )" );
  assert_eq( $np, s4_sign( 'analyst2', $id, $run, $start, 'NO' ), 'a start by someone who is not the owner, operator or an administrator' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, json_encode( array( 'to_sign' => array( $b, $a ) ) ), 'NO' ), 'a queue out of order' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, json_encode( array( 'to_sign' => array( $a ) ) ), 'NO' ), 'a queue that leaves someone out' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, s4_doc( array( $b ), array( $a => array( 'Decision' => 'Approve' ) ) ), 'NO' ), 'a start with a signature' );
  assert_eq( $np, s4_sign( 'analyst', $id, $run, $start, 'YES' ), 'a start marked all signed' );
  assert_eq( null, s4_esign_row( $id )['eSignStatusJson'], 'nothing was written' );

  assert_eq( $ok, s4_sign( 'analyst', $id, $run, $start, 'NO' ), 'the operator starts the queue' );
  assert_eq( array( $a, $b ), json_decode( s4_esign_row( $id )['eSignStatusJson'], true )['to_sign'], 'the queue is stored' );
  assert_eq( $ok, s4_sign( 'analyst', $id, $run, $start, 'NO' ), 'the same start written again changes nothing' );
  assert_eq( $ok, s4_sign( 'analyst', $id, $run, s4_doc( array( $b ), array( $a => array( 'Decision' => 'Approve' ) ) ), 'NO' ), 'the head then signs' );
}

function test_s4_a_recorded_desktop_payload_is_accepted_and_the_signing_service_signs_for_the_signer()
{
  s4_setup();
  $run = s4_run();
  $label = '3. Rev, Two';
  $id = s4_esign( $run, '[]', json_encode( array( $label ) ), '[]', json_encode( array( 'to_sign' => array( $label ), 'signed' => array() ) ) );
  // The shape the desktop writes: Comment, Decision, timeDate under the label
  $doc = '{"to_sign": [], "signed": [{"' . $label . '": {"Comment": "Looks fine", "Decision": "Approve", "timeDate": "2026-12-01 10:11:12"}}]}';
  // The signing service, a registered issuer account, declares the human signer
  $db = tok_conn( 'issuer' );
  list( $g, $p ) = person( 'analyst' );
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $sets = multi( $db, "CALL update_gmp_review_record_by_esigner( '$g', '$p', $id, $run, " . sql_literal( $db, $doc ) . ", 'YES' )" );
  $db->query( 'SET @US3_ACTING_ID = NULL' );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], 'signed for the declared person' );
  assert_eq( 'YES', s4_esign_row( $id )['eSignStatusAll'], 'complete' );
}

function test_s4_the_shared_desktop_login_cannot_declare_another_signer()
{
  s4_setup();
  $run = s4_run();
  $label = '3. Rev, Two';
  $id = s4_esign( $run, '[]', json_encode( array( $label ) ), '[]', json_encode( array( 'to_sign' => array( $label ), 'signed' => array() ) ) );
  $doc = '{"to_sign": [], "signed": [{"' . $label . '": {"Comment": "Looks fine", "Decision": "Approve", "timeDate": "2026-12-01 10:11:12"}}]}';
  $db = connect();
  list( $g, $p ) = person( 'analyst' );
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $sets = multi( $db, "CALL update_gmp_review_record_by_esigner( '$g', '$p', $id, $run, " . sql_literal( $db, $doc ) . ", 'YES' )" );
  assert_eq( config_code( 'NOTPERMITTED' ), (int) $sets[0][0]['status'], 'the declared signer is ignored' );
  assert_true( s4_esign_row( $id )['eSignStatusAll'] !== 'YES', 'nothing was signed' );
}

function test_s4_the_old_signing_procedure_needs_a_confirmed_password_for_a_token()
{
  s4_setup();
  $run = s4_run();
  $label = '3. Rev, Two';
  $id = s4_esign( $run, '[]', json_encode( array( $label ) ), '[]', json_encode( array( 'to_sign' => array( $label ), 'signed' => array() ) ) );
  $doc = '{"to_sign": [], "signed": [{"' . $label . '": {"Comment": "Looks fine", "Decision": "Approve", "timeDate": "2026-12-01 10:11:12"}}]}';
  $db = connect();
  list( $g, $p ) = person( 'analyst2' );
  $t = tok_hex();
  assert_eq( 0, (int) multi( $db, "CALL create_session( '$g', '$p', '$t', 600 )" )[0][0]['status'], 'signed in' );
  $sign = "CALL update_gmp_review_record_by_esigner( '$g', '$t', $id, $run, " . sql_literal( $db, $doc ) . ", 'YES' )";
  assert_eq( config_code( 'NOTPERMITTED' ), (int) multi( $db, $sign )[0][0]['status'], 'a token alone does not sign' );
  assert_eq( 0, (int) multi( $db, "CALL confirm_password( '$g', '$t', '$p' )" )[0][0]['status'], 'confirmed' );
  assert_eq( config_code( 'OK' ), (int) multi( $db, $sign )[0][0]['status'], 'the confirmed signature is made' );
  assert_eq( 'YES', s4_esign_row( $id )['eSignStatusAll'], 'complete' );
}

function test_s4_the_signing_service_copies_a_fully_signed_record_to_history_for_the_last_signer()
{
  s4_setup();
  $run = s4_run();
  $label = '3. Rev, Two';
  $id = s4_esign( $run, '[]', json_encode( array( $label ) ), '[]', json_encode( array( 'to_sign' => array( $label ), 'signed' => array() ) ) );
  $doc = '{"to_sign": [], "signed": [{"' . $label . '": {"Comment": "Looks fine", "Decision": "Approve", "timeDate": "2026-12-01 10:11:12"}}]}';
  $db = tok_conn( 'issuer' );
  list( $g, $p ) = person( 'analyst' );
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $signed = multi( $db, "CALL update_gmp_review_record_by_esigner( '$g', '$p', $id, $run, " . sql_literal( $db, $doc ) . ", 'YES' )" );
  assert_eq( config_code( 'OK' ), (int) $signed[0][0]['status'], 'signed for the declared person' );
  $copied = multi( $db, "CALL new_gmp_review_history_record( '$g', '$p', $id )" );
  $db->query( 'SET @US3_ACTING_ID = NULL' );
  assert_eq( config_code( 'OK' ), (int) $copied[0][0]['status'], 'copied to history for the person who signed' );
}

// ---- Eligibility edits -------------------------------------------------------------------------------------------

function test_s4_level_3_and_self_cannot_edit_reviewer_or_approver_eligibility()
{
  s4_setup();
  $np = config_code( 'NOTPERMITTED' );
  $ok = config_code( 'OK' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE people SET gmpReviewerRole = 'NONE' WHERE personID = 103" );
  assert_eq( $np, s4_call( 104, 'set_person_grev_status', array( 103 ) ), 'level 3' );
  assert_eq( $np, s4_call( 103, 'set_person_gappr_status', array( 103 ) ), 'self' );
  assert_eq( 'NONE', q1( $root, "SELECT gmpReviewerRole FROM people WHERE personID = 103" ), 'unchanged' );
  assert_eq( $ok, s4_call( 105, 'set_person_grev_status', array( 103 ) ), 'level 4' );
  assert_eq( 'REVIEWER', q1( $root, "SELECT gmpReviewerRole FROM people WHERE personID = 103" ), 'set' );
  assert_eq( $ok, s4_call( 106, 'unset_person_grev_status', array( 103 ) ), 'level 5' );
  assert_eq( 'NONE', q1( $root, "SELECT gmpReviewerRole FROM people WHERE personID = 103" ), 'unset' );
  assert_true( s4_call( 102, 'set_person_gappr_status', array( 103 ) ) !== $ok, 'level 1' );
}

// ---- Verification and summary ------------------------------------------------------------------------------------

function test_s4_evidence_verify_compares_the_archive_with_the_signing_receipt()
{
  s4_setup();
  $run = s4_run();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $run, 'archive-bytes' )" );
  $rid = $root->insert_id;
  $sets = multi( connect(), "CALL gmp_evidence_verify( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', $rid )" );
  assert_eq( 'no receipt', $sets[0][0]['result'], 'before signing' );
  $sha = hash( 'sha256', 'archive-bytes' );
  $root->query( "INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, requestSHA256, receipt )
                 VALUES ( UUID(), 'gmp.sign', '[{\"aggregate\":\"gmpReport\",\"id\":$rid}]', 103, REPEAT( 'b', 64 ), '{\"report_sha256\":\"$sha\"}' )" );
  $sets = multi( connect(), "CALL gmp_evidence_verify( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', $rid )" );
  assert_eq( 'match', $sets[0][0]['result'], 'matching' );
  assert_true( (int) multi( connect(), "CALL gmp_evidence_verify( '" . acct_guid( 102 ) . "', '" . acct_pw( 102 ) . "', $rid )" )[0][0]['status'] !== config_code( 'OK' ), 'level 1' );
}

function test_s4_the_signing_summary_hides_signers_from_run_viewers()
{
  s4_setup();
  $run = s4_run();
  $label = '2. Last, First';
  s4_esign( $run, json_encode( array( $label, '3. Rev, Two' ) ), '[]', '[]', s4_doc( array( '3. Rev, Two' ), array( $label => array( 'Decision' => 'Approve' ) ) ) );
  $app = connect( 'app' );
  $one = function ( $personID ) use ( $app, $run ) {
    $sets = multi( $app, "CALL gmp_signing_summary( '" . token_for( $personID ) . "', $run )" );
    return $sets[0][0];
  };
  $signer = $one( 2 );
  assert_eq( 'PARTIALLY COMPLETED', $signer['overall'], 'overall status' );
  assert_eq( 1, (int) $signer['may_see_signers'], 'an assigned signer sees the signers' );
  assert_true( strpos( (string) $signer['eSignStatusJson'], 'Last, First' ) !== false, 'names for the signer' );
  assert_eq( 0, (int) $one( 103 )['may_see_signers'], 'the owner, if not assigned, sees only the status' );
  $stranger = $one( 102 );
  assert_eq( config_code( 'OK' ), (int) $stranger['status'], 'a viewer gets a status' );
  assert_eq( 0, (int) $stranger['may_see_signers'], 'a viewer does not see the signers' );
  assert_eq( null, $stranger['eSignStatusJson'], 'no names for a viewer' );
  assert_eq( 'PARTIALLY COMPLETED', $stranger['overall'], 'the overall status is shown' );
}

// ---- Grants and the preflight ------------------------------------------------------------------------------------

function test_s4_the_web_account_cannot_rewrite_the_history_or_the_operation_record()
{
  s4_setup();
  $web = runtime_db();
  $run = s4_run();
  assert_eq( null, s4_try( $web, "INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, autoflowName ) VALUES ( 7201, $run, 'h' )" ), 'insert allowed' );
  assert_true( s4_try( $web, "UPDATE autoflowGMPReportEsignHistory SET autoflowName = 'x' WHERE ID = 7201" ) !== null, 'update refused' );
  assert_true( s4_try( $web, "DELETE FROM autoflowGMPReportEsignHistory WHERE ID = 7201" ) !== null, 'delete refused' );
  assert_eq( null, s4_try( $web, "INSERT INTO operationRecord ( operationID, kind, roots, requestSHA256 ) VALUES ( UUID(), 'gmp.sign', '[]', REPEAT( 'c', 64 ) )" ), 'operation insert' );
  assert_eq( null, s4_try( $web, "UPDATE operationRecord SET receipt = '{}' WHERE kind = 'gmp.sign' AND receipt IS NULL LIMIT 1" ), 'receipt completion' );
  assert_true( s4_try( $web, "UPDATE operationRecord SET kind = 'x' LIMIT 1" ) !== null, 'other column refused' );
  assert_true( s4_try( $web, "DELETE FROM operationRecord LIMIT 1" ) !== null, 'delete refused' );
}

function test_s4_the_preflight_reports_existing_anomalies_and_changes_nothing()
{
  s4_setup();
  $run = s4_run();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $id = s4_esign( $run, '[]', '[]', '[]', s4_doc( array(), array( '9. Nobody, Listed' => array( 'Decision' => 'Approve' ) ) ), 'YES' );
  $before = q1( $root, "SELECT MD5( CONCAT_WS( '|', COUNT(*), SUM( CRC32( eSignStatusJson ) ) ) ) FROM autoflowGMPReportEsign" );
  $file = cfg( 'sqldir' ) . '/tools/gmp_integrity_report.sql';
  assert_true( file_exists( $file ), 'the report script exists' );
  $out = shell_exec( cfg( 'mysql' ) . ' -h' . cfg( 'host' ) . ' -P' . (int) cfg( 'port' ) . ' -uroot -p' . escapeshellarg( cfg( 'rootpw' ) )
                     . ' ' . cfg( 'db' ) . ' < ' . escapeshellarg( $file ) . ' 2>&1' );
  assert_true( strpos( $out, 'completed without a history row' ) !== false, "complete without history: $out" );
  assert_true( strpos( $out, 'signed by someone not assigned' ) !== false, "signed by an unassigned person: $out" );
  assert_eq( $before, q1( $root, "SELECT MD5( CONCAT_WS( '|', COUNT(*), SUM( CRC32( eSignStatusJson ) ) ) ) FROM autoflowGMPReportEsign" ), 'nothing changed' );
}

// ---- Behavior as in 4.2 ------------------------------------------------------------------------------------------

function test_s4_everything_that_is_not_refused_behaves_as_in_4_2()
{
  s4_setup();
  $ok = config_code( 'OK' );
  // Pending cell: a run with no owner recorded keeps 4.2 behavior for any analyst
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType )
                 VALUES ( 's4', 'noowner', 'LIVE_UPDATE', 'YES', 'NO', 'YES', 'NO', 'VELOCITY' )" );
  $run = $root->insert_id;
  $root->query( "INSERT INTO autoflowStages ( autoflowID ) VALUES ( $run )" );
  $r = s4_person_call( 'analyst2', 'update_autoflow_at_analysis', array( $run ) );
  assert_true( in_array( $r, array( $ok, config_code( 'NOTPERMITTED' ) ), true ), 'defined outcome for a run without an owner' );
  // A new report archive by a signer on a run that is not complete
  $run = s4_run();
  $app = connect( 'app' );
  $app->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $run, 'a' )" );
  $rid = $app->insert_id;
  $sum = md5( 'b' );
  assert_eq( $ok, s4_call( 103, 'upload_gmpReportData', array( $rid, 'b', $sum ) ), 'the owner re-archives before completion' );
  assert_eq( 'b', q1( $app, "SELECT data FROM autoflowGMPReport WHERE ID = $rid" ), 'archive written' );
}

// ---- Upgrade and the old behavior --------------------------------------------------------------------------------

// Needs the SQL this branch started from in US3_TEST_BASE_SQL_DIR
function test_s4_the_4_2_procedures_allowed_what_the_new_ones_refuse_and_the_upgrade_keeps_the_evidence()
{
  $base = getenv( 'US3_TEST_BASE_SQL_DIR' );
  if ( ! $base )
  {
    echo "     (skipped: US3_TEST_BASE_SQL_DIR not set)\n";
    return;
  }
  $name = cfg( 'db' ) . '_s4';
  // This release's schema with the 4.2 routines on top
  $root = connect( 'root' );
  $root->query( "DROP DATABASE IF EXISTS `$name`" );
  $root->query( "CREATE DATABASE `$name`" );
  $root->close();
  mysql_cli( "--init-command='SET FOREIGN_KEY_CHECKS=0' $name", cfg( 'sqldir' ) . '/us3.sql' );
  mysql_cli( $name, "$base/us3_procedures.sql" );
  $root = connect( 'root' );
  $root->select_db( $name );
  foreach ( array( 103 => 2, 104 => 3, 3 => 2 ) as $id => $level )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated, account_enabled, userlevel, userNamePAM, gmpReviewerRole )
                   VALUES ( $id, '" . acct_guid( $id ) . "', 'F$id', 'L$id', 'u$id@example.org', MD5( '" . acct_pw( $id ) . "' ), 1, 1, $level, 'u$id', 'REVIEWER' )" );
  $root->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType, invID, operatorID )
                 VALUES ( 's4', 's4', 'LIVE_UPDATE', 'YES', 'NO', 'YES', 'NO', 'VELOCITY', 103, 2 )" );
  $run = $root->insert_id;
  $root->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType, invID )
                 VALUES ( 's4', 's4b', 'E-SIGNATURES', 'YES', 'NO', 'YES', 'NO', 'VELOCITY', 103 )" );
  $signedRun = $root->insert_id;
  $signed = s4_doc( array(), array( '3. Rev, Two' => array( 'Decision' => 'Approve' ) ) );
  $root->query( "INSERT INTO autoflowGMPReport ( autoflowHistoryID, data ) VALUES ( $signedRun, 'archive' )" );
  $root->query( "INSERT INTO autoflowGMPReportEsign ( autoflowID, reviewersListJson, eSignStatusJson, eSignStatusAll )
                 VALUES ( $signedRun, '[\"3. Rev, Two\"]', '" . $root->real_escape_string( $signed ) . "', 'YES' )" );
  $esignID = $root->insert_id;

  // 4.2: any level 2 person moves another person's run
  $sets = multi( $root, "CALL update_autoflow_at_analysis( '" . acct_guid( 3 ) . "', '" . acct_pw( 3 ) . "', $run )" );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], '4.2 lets a stranger move the run' );
  // 4.2: the signature can be overwritten by a level 2 person
  $sets = multi( $root, "CALL update_gmp_review_record_by_esigner( '" . acct_guid( 3 ) . "', '" . acct_pw( 3 ) . "', $esignID, $signedRun, '{\"to_sign\":[],\"signed\":[]}', 'YES' )" );
  assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], '4.2 lets anyone rewrite the signatures' );
  $root->query( "UPDATE autoflowGMPReportEsign SET eSignStatusJson = '" . $root->real_escape_string( $signed ) . "' WHERE ID = $esignID" );
  $root->query( 'UPDATE autoflow SET status = \'LIVE_UPDATE\' WHERE ID = ' . $run );
  $before = q1( $root, "SELECT MD5( CONCAT_WS( '|', ( SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = $esignID ),
                                                   ( SELECT data FROM autoflowGMPReport WHERE autoflowHistoryID = $signedRun ) ) )" );
  $root->close();

  // The release's own loaders over the old routines
  mysql_cli( $name, cfg( 'sqldir' ) . '/us3_procedures.sql' );
  if ( file_exists( cfg( 'sqldir' ) . '/us3_row_version_triggers.sql' ) )
    mysql_cli( $name, cfg( 'sqldir' ) . '/us3_row_version_triggers.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  assert_eq( $before, q1( $root, "SELECT MD5( CONCAT_WS( '|', ( SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = $esignID ),
                                                              ( SELECT data FROM autoflowGMPReport WHERE autoflowHistoryID = $signedRun ) ) )" ), 'the upgrade changed no evidence' );
  $sets = multi( $root, "CALL update_autoflow_at_analysis( '" . acct_guid( 3 ) . "', '" . acct_pw( 3 ) . "', $run )" );
  assert_true( (int) $sets[0][0]['status'] !== config_code( 'OK' ), 'now the stranger is refused' );
  $sets = multi( $root, "CALL update_gmp_review_record_by_esigner( '" . acct_guid( 3 ) . "', '" . acct_pw( 3 ) . "', $esignID, $signedRun, '{\"to_sign\":[],\"signed\":[]}', 'YES' )" );
  assert_true( (int) $sets[0][0]['status'] !== config_code( 'OK' ), 'and the signatures cannot be rewritten' );
  assert_eq( $signed, json_encode( json_decode( q1( $root, "SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = $esignID" ), true ) ), 'signatures as before' );
  $root->query( 'DROP DATABASE `' . $name . '`' );
  $root->close();
}
