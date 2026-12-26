<?php
// The FITMEN writers: fitmen_update_editData, fitmen_delete_model, fitmen_complete_stage.

const FM_SERVICE  = 9101;  // analyst-level service person, a member of nothing
const FM_STRANGER = 9102;  // analyst who is neither owner nor operator

function fm_code( $name )
{
  $db = connect();
  $db->query( 'CALL config()' );
  return (int) q1( $db, "SELECT @$name" );
}

function fm_people()
{
  static $done = false;
  if ( $done )
    return;
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  make_person( $root, FM_SERVICE, 2 );
  make_person( $root, FM_STRANGER, 2 );
  // The service's database account, registered so it may declare the person it acts for
  $root->query( "CREATE USER IF NOT EXISTS 'us3t_fm_service'@'%' IDENTIFIED BY 'fm-pw'" );
  $root->query( "GRANT SELECT, EXECUTE ON `" . cfg( 'db' ) . "`.* TO 'us3t_fm_service'@'%'" );
  $root->query( "INSERT IGNORE INTO authSessionIssuer ( dbUser ) VALUES ( 'us3t_fm_service' )" );
  $done = true;
}

// A GMP run at ANALYSIS owned by the first analyst (2) and operated by the second (3), with requests
// 1.A.260 and 1.A.280 (one channel) and 2.A.260, an edit per request, two fit-meniscus models with
// noises and a plain 2DSA model on the 1.A.260 edit. Returns the IDs.
function fm_seed( $gmp = 'YES' )
{
  static $n = 0;
  $n++;
  fm_people();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( "SET SESSION sql_mode = ''" );
  $name = "fm-run-$n";
  $root->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType, invID, operatorID, filename )
                 VALUES ( '$name', '$name', 'ANALYSIS', 'YES', 'NO', '$gmp', 'NO', 'VELOCITY', 2, 3, '$name' )" );
  $run = $root->insert_id;
  $root->query( "INSERT INTO autoflowStages ( autoflowID ) VALUES ( $run )" );
  $root->query( "INSERT INTO autoflowStatus ( autoflowID ) VALUES ( $run )" );
  $status = $root->insert_id;
  $root->query( "UPDATE autoflow SET statusID = $status WHERE ID = $run" );
  $root->query( "INSERT INTO experiment ( experimentID, projectID, runID, label ) VALUES ( 9000 + $n, 1, '$name', '$name' )" );
  $exp = 9000 + $n;
  $root->query( "INSERT INTO rawData ( rawDataGUID, label, filename, experimentID, solutionID, channelID )
                 VALUES ( UUID(), '$name', '$name.RI.1.A.260.auc', $exp, 1, 1 )" );
  $raw = $root->insert_id;

  $ids = array( 'run' => $run, 'status' => $status, 'exp' => $exp, 'name' => $name );
  foreach ( array( 'r260' => '1.A.260', 'r280' => '1.A.280', 'r2a' => '2.A.260' ) as $key => $triple )
  {
    $root->query( "INSERT INTO autoflowAnalysis ( tripleName, filename, aprofileGUID, invID, autoflowID, statusJson, status )
                   VALUES ( '$triple', '$name', UUID(), 2, $run, '{\"to_process\":[\"2DSA_IT\"],\"submitted\":\"FITMEN\"}', 'WAIT' )" );
    $ids[ $key ] = $root->insert_id;
    $root->query( "INSERT INTO autoflowAnalysisStages ( requestID ) VALUES ( {$ids[ $key ]} )" );
    list( $c, $h, $w ) = explode( '.', $triple );
    $root->query( "INSERT INTO editedData ( rawDataID, editGUID, label, filename, data, comment )
                   VALUES ( $raw, UUID(), '$name', '$name.e1.RI.$c.$h.$w.xml', '<meniscus radius=\"5.90000\"/>', '' )" );
    $ids[ 'e' . substr( $key, 1 ) ] = $root->insert_id;
  }
  $edit = $ids['e260'];
  foreach ( array( 'm1' => "$name.1A260.e1_a1_2DSA-FM_i01-m59000", 'm2' => "$name.1A260.e1_a1_2DSA-FM_i02-m59100",
                   'plain' => "$name.1A260.e1_a0_2DSA_00001.model" ) as $key => $descr )
  {
    $root->query( "INSERT INTO model ( modelGUID, editedDataID, description, xml, variance, meniscus )
                   VALUES ( UUID(), $edit, '$descr', '<model/>', 0.0001, 5.9 )" );
    $ids[ $key ] = $root->insert_id;
    $root->query( "INSERT INTO modelPerson ( modelID, personID ) VALUES ( {$ids[ $key ]}, 2 )" );
    $root->query( "INSERT INTO noise ( noiseGUID, editedDataID, modelID, noiseType, description, xml )
                   VALUES ( UUID(), $edit, {$ids[ $key ]}, 'ti_noise', '$descr', '<noise/>' )" );
  }
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  return $ids;
}

function fm_conn()
{
  fm_people();
  return new mysqli( cfg( 'host' ), 'us3t_fm_service', 'fm-pw', cfg( 'db' ), cfg( 'port' ) );
}

// A connection set up as a unit of work for the acting person, through the service person
function fm_unit( $acting, $begin = true )
{
  $db = fm_conn();
  $db->query( "SET @US3_ACTING_ID = $acting, @US3_COORDINATED = 1" );
  if ( $begin )
    $db->query( 'START TRANSACTION' );
  return $db;
}

function fm_as( $db, $proc, $id, $args )
{
  $all = array_merge( array( acct_guid( $id ), acct_pw( $id ) ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')';
  $sets = multi( $db, $sql );
  return (int) $sets[0][0]['status'];
}

function fm_edit( $db, $req, $edit, $data, $checksum = null )
{
  return fm_as( $db, 'fitmen_update_editData', FM_SERVICE,
                array( $req, $edit, $data, $checksum === null ? md5( $data ) : $checksum ) );
}

function fm_state( $ids )
{
  $db = connect( 'app' );
  return array(
    'edits'  => q( $db, "SELECT editedDataID, data FROM editedData WHERE editedDataID IN ( {$ids['e260']}, {$ids['e280']}, {$ids['e2a']} ) ORDER BY 1" ),
    'models' => q( $db, "SELECT modelID FROM model WHERE editedDataID = {$ids['e260']} ORDER BY 1" ),
    'noises' => q( $db, "SELECT noiseID FROM noise WHERE editedDataID = {$ids['e260']} ORDER BY 1" ),
    'mp'     => q( $db, "SELECT modelID FROM modelPerson WHERE modelID IN ( {$ids['m1']}, {$ids['m2']}, {$ids['plain']} ) ORDER BY 1" ),
    'stages' => q( $db, "SELECT requestID, analysisFitmen FROM autoflowAnalysisStages WHERE requestID IN ( {$ids['r260']}, {$ids['r280']}, {$ids['r2a']} ) ORDER BY 1" ),
    'wait'   => q( $db, "SELECT requestID, nextWaitStatus FROM autoflowAnalysis WHERE autoflowID = {$ids['run']} ORDER BY 1" ),
    'audit'  => q1( $db, "SELECT analysis FROM autoflowStatus WHERE ID = {$ids['status']}" ),
  );
}

function test_fm_the_existing_writers_refuse_the_service_person_acting_for_the_owner()
{
  $ids = fm_seed();
  $db  = fm_unit( 2 );
  $data = '<meniscus radius="5.91000"/>';
  $st = fm_as( $db, 'upload_editData', FM_SERVICE, array( $ids['e260'], $data, md5( $data ) ) );
  assert_eq( config_code( 'NOTPERMITTED' ), $st, 'upload_editData judges the service login, not the acting owner' );
  $st = fm_as( $db, 'delete_model', FM_SERVICE, array( $ids['m1'] ) );
  assert_eq( config_code( 'NOTPERMITTED' ), $st, 'delete_model judges the service login, not the acting owner' );
  $db->query( 'ROLLBACK' );
}

function test_fm_writers_write_for_the_owner_the_operator_and_an_admin()
{
  $ids = fm_seed();
  foreach ( array( 2 => 'owner', 3 => 'operator', 4 => 'admin' ) as $acting => $role )
  {
    $db = fm_unit( $acting );
    $data = "<meniscus radius=\"5.9$acting\"/>";
    assert_eq( 0, fm_edit( $db, $ids['r260'], $ids['e260'], $data ), "$role: edit" );
    assert_eq( 0, fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['m2'] ) ), "$role: model" );
    assert_eq( 0, fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), "$role: stage" );
    assert_eq( $data, q1( $db, "SELECT data FROM editedData WHERE editedDataID = {$ids['e260']}" ), "$role: edit written" );
    assert_eq( 0, (int) q1( $db, "SELECT COUNT(*) FROM model WHERE modelID = {$ids['m2']}" ), "$role: model gone" );
    assert_eq( 'STARTED', q1( $db, "SELECT analysisFitmen FROM autoflowAnalysisStages WHERE requestID = {$ids['r260']}" ), "$role: stage" );
    $db->query( 'ROLLBACK' );
  }
}

function test_fm_writers_refuse_another_analyst_and_change_nothing()
{
  $ids = fm_seed();
  $before = fm_state( $ids );
  $db = fm_unit( FM_STRANGER );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_edit( $db, $ids['r260'], $ids['e260'], '<x/>' ), 'edit' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['m1'] ) ), 'model' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), 'stage' );
  $db->query( 'COMMIT' );
  assert_eq( $before, fm_state( $ids ), 'nothing changed' );
}

function test_fm_an_unregistered_account_cannot_declare_the_owner()
{
  $ids = fm_seed();
  $before = fm_state( $ids );
  $db = connect( 'secure' );
  $db->query( 'SET @US3_ACTING_ID = 2, @US3_COORDINATED = 1' );
  $db->query( 'START TRANSACTION' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_edit( $db, $ids['r260'], $ids['e260'], '<x/>' ), 'edit' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), 'stage' );
  $db->query( 'COMMIT' );
  assert_eq( $before, fm_state( $ids ), 'nothing changed' );
}

function test_fm_writers_run_only_inside_a_coordinated_transaction()
{
  $ids = fm_seed();
  $before = fm_state( $ids );

  $db = fm_conn();
  $db->query( "SET @US3_ACTING_ID = 2" );
  $db->query( 'START TRANSACTION' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_edit( $db, $ids['r260'], $ids['e260'], '<x/>' ), 'not coordinated' );
  $db->query( 'COMMIT' );

  $db = fm_unit( 2, false );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), 'no transaction' );
  assert_eq( $before, fm_state( $ids ), 'nothing changed' );
}

function test_fm_edit_must_be_in_the_requests_run_and_channel()
{
  $ids = fm_seed();
  $other = fm_seed();
  $db = fm_unit( 2 );
  assert_eq( 0, fm_edit( $db, $ids['r260'], $ids['e280'], '<a/>' ), 'a sibling wavelength of the channel' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_edit( $db, $ids['r260'], $ids['e2a'], '<b/>' ), 'another channel' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_edit( $db, $ids['r260'], $other['e260'], '<c/>' ), 'another run' );
  assert_eq( fm_code( 'NO_EDITDATA' ), fm_edit( $db, $ids['r260'], 99999999, '<d/>' ), 'no such edit' );
  assert_eq( fm_code( 'BAD_CHECKSUM' ), fm_edit( $db, $ids['r260'], $ids['e260'], '<e/>', md5( 'other' ) ), 'bad checksum' );
  $db->query( 'ROLLBACK' );
}

function test_fm_delete_model_takes_only_the_requests_fit_meniscus_models()
{
  $ids = fm_seed();
  $db = fm_unit( 2 );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['plain'] ) ), 'a plain 2DSA model' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r280'], $ids['m1'] ) ), 'a model of another request' );
  assert_eq( fm_code( 'NO_MODEL' ), fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], 99999999 ) ), 'no such model' );
  assert_eq( 0, fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['m1'] ) ), 'a fit-meniscus model' );
  assert_eq( 0, (int) q1( $db, "SELECT COUNT(*) FROM noise WHERE modelID = {$ids['m1']}" ), 'its noise' );
  assert_eq( 0, (int) q1( $db, "SELECT COUNT(*) FROM modelPerson WHERE modelID = {$ids['m1']}" ), 'its modelPerson' );
  assert_eq( 1, (int) q1( $db, "SELECT COUNT(*) FROM noise WHERE modelID = {$ids['m2']}" ), 'the kept model keeps its noise' );
  $db->query( 'ROLLBACK' );

  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO access_run_import ( acceptID, experimentID, operatorID, investigatorID, imported_at_utc )
                 VALUES ( 900000 + {$ids['exp']}, {$ids['exp']}, 3, 2, UTC_TIMESTAMP() )" );
  $db = fm_unit( 4 );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['m1'] ) ), 'a bound experiment, even for an admin' );
  $db->query( 'ROLLBACK' );
}

function test_fm_complete_stage_refuses_a_stage_already_taken()
{
  $ids = fm_seed();
  $db = fm_unit( 2 );
  assert_eq( 0, fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), 'unknown to STARTED' );
  assert_eq( config_code( 'CLAIM_LEGACY' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), 'again' );
  $db->query( 'COMMIT' );

  // An old desktop session took it with fitmen_autoflow_analysis_status
  $app = connect( 'app' );
  list( $g, $p ) = person( 'analyst' );
  $sets = multi( $app, "CALL fitmen_autoflow_analysis_status( '$g', '$p', {$ids['r280']} )" );
  assert_eq( 1, (int) $sets[0][0]['status'], 'the old claim took the stage' );
  $db = fm_unit( 2 );
  assert_eq( config_code( 'CLAIM_LEGACY' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r280'] ) ), 'old claim held' );
  $db->query( 'ROLLBACK' );

  $future = json_encode( array( 'owner' => uuid(), 'kind' => 'desktop', 'person' => 2, 'expires' => '2999-01-01 00:00:00' ) );
  $past   = json_encode( array( 'owner' => uuid(), 'kind' => 'desktop', 'person' => 2, 'expires' => '2000-01-01 00:00:00' ) );
  $app->query( "UPDATE autoflowAnalysisStages SET analysisFitmen = '" . $app->real_escape_string( $future ) . "' WHERE requestID = {$ids['r2a']}" );
  $db = fm_unit( 2 );
  assert_eq( config_code( 'CLAIM_BUSY' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r2a'] ) ), 'live claim' );
  $db->query( 'ROLLBACK' );
  $app->query( "UPDATE autoflowAnalysisStages SET analysisFitmen = '" . $app->real_escape_string( $past ) . "' WHERE requestID = {$ids['r2a']}" );
  $db = fm_unit( 2 );
  assert_eq( config_code( 'CLAIM_EXPIRED' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r2a'] ) ), 'expired claim' );
  $db->query( 'ROLLBACK' );
}

function test_fm_guard_needs_a_live_request_of_a_live_gmp_run()
{
  $ids = fm_seed();
  $dev = fm_seed( 'NO' );
  $app = connect( 'app' );
  $app->query( "INSERT INTO autoflowAnalysisHistory SELECT * FROM autoflowAnalysis WHERE requestID = {$ids['r2a']}" );
  $app->query( "DELETE FROM autoflowAnalysis WHERE requestID = {$ids['r2a']}" );
  $app->query( "UPDATE autoflowAnalysis SET autoflowID = 99999999 WHERE requestID = {$ids['r280']}" );

  $db = fm_unit( 4 );
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r2a'] ) ), 'request in history' );
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r280'] ) ), 'run missing' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $dev['r260'] ) ), 'not a GMP run' );
  $db->query( 'ROLLBACK' );
}

// The whole decision in one transaction: the new writers and the existing audit and release procedures
// commit together, and a rollback after any of them leaves nothing behind
function test_fm_a_decision_commits_or_rolls_back_as_one()
{
  $ids = fm_seed();
  $before = fm_state( $ids );
  $decide = function ( $db ) use ( $ids )
  {
    assert_eq( 0, fm_edit( $db, $ids['r260'], $ids['e260'], '<meniscus radius="5.93000"/>' ), 'edit 260' );
    assert_eq( 0, fm_edit( $db, $ids['r260'], $ids['e280'], '<meniscus radius="5.93000"/>' ), 'edit 280' );
    assert_eq( 0, fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['m2'] ) ), 'model' );
    assert_eq( 0, fm_as( $db, 'fitmen_complete_stage', FM_SERVICE, array( $ids['r260'] ) ), 'stage' );
    assert_eq( 0, fm_as( $db, 'update_autoflowStatusAnalysisFitmen_record', FM_SERVICE,
                         array( $ids['status'], $ids['run'], '1 / A / 260', 'modified, by Fname, Lname' ) ), 'audit' );
    foreach ( array( 'r260', 'r280' ) as $r )
      assert_eq( 0, fm_as( $db, 'update_autoflow_analysis_record_at_fitmen', FM_SERVICE, array( $ids[ $r ] ) ), "release $r" );
    assert_eq( 1, (int) $db->query( 'SELECT @@in_transaction' )->fetch_row()[0], 'no procedure ended the transaction' );
  };

  $db = fm_unit( 2 );
  $decide( $db );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, fm_state( $ids ), 'a rollback leaves nothing' );

  $db = fm_unit( 2 );
  $decide( $db );
  $db->query( 'COMMIT' );
  $after = fm_state( $ids );
  assert_eq( '<meniscus radius="5.93000"/>', $after['edits'][1]['data'], 'sibling edit committed' );
  assert_eq( array( array( 'modelID' => (string) $ids['m1'] ), array( 'modelID' => (string) $ids['plain'] ) ), $after['models'], 'one model removed' );
  assert_eq( 'COMPLETE', $after['wait'][0]['nextWaitStatus'], 'released' );
  assert_eq( null, $after['wait'][2]['nextWaitStatus'], 'other channel not released' );
  assert_true( strpos( $after['audit'], 'modified, by Fname, Lname' ) !== false, 'audit entry' );
}

function test_fm_capabilities()
{
  $db = connect( 'secure' );
  list( $g, $p ) = person( 'analyst' );
  $sets = multi( $db, "CALL gmp_fitmen_capabilities( '$g', '$p' )" );
  assert_eq( array( 'outcome' => 'OK', 'operation' => 'fitmen_complete', 'contract_version' => '1' ), $sets[0][0], 'capabilities' );
  $sets = multi( $db, "CALL gmp_fitmen_capabilities( '$g', 'wrong' )" );
  assert_eq( 'NOT_PERMITTED', $sets[0][0]['outcome'], 'bad credential' );
}

function test_fm_an_interference_request_matches_its_660_edit()
{
  $ids = fm_seed();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "SET SESSION sql_mode = ''" );
  $root->query( "UPDATE autoflowAnalysis SET tripleName = '1.A.Interference' WHERE requestID = {$ids['r260']}" );
  $root->query( "UPDATE editedData SET filename = '{$ids['name']}.e1.IP.1.A.660.xml' WHERE editedDataID = {$ids['e260']}" );
  $db = fm_unit( 2 );
  assert_eq( 0, fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r260'], $ids['m2'] ) ), 'interference model' );
  assert_eq( config_code( 'NOTPERMITTED' ), fm_as( $db, 'fitmen_delete_model', FM_SERVICE, array( $ids['r280'], $ids['m1'] ) ), 'not the 280 request' );
  $db->query( 'ROLLBACK' );
}
