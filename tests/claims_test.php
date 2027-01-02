<?php
// Claim procedures and the run lock.

// Creates a run with its stages, ABDE, VEL-MWL and one analysis stages row. Returns [runID, requestID].
function new_run( $db = null )
{
  $db = $db ?: connect( 'app' );
  $db->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType )
               VALUES ( 'claims-test', 'claims-test', 'LIVE_UPDATE', 'YES', 'NO', 'YES', 'NO', 'VELOCITY' )" );
  $run = $db->insert_id;
  $db->query( "INSERT INTO autoflowStages ( autoflowID ) VALUES ( $run )" );
  $db->query( "INSERT INTO autoflowAnalysisABDEStages ( autoflowID ) VALUES ( $run )" );
  $db->query( "INSERT INTO autoflowAnalysisVelMwlStages ( autoflowID ) VALUES ( $run )" );
  $db->query( "INSERT INTO autoflowAnalysis ( tripleName, filename, aprofileGUID, invID, autoflowID )
               VALUES ( '1.A.260', 'claims-test', UUID(), 2, $run )" );
  $req = $db->insert_id;
  $db->query( "INSERT INTO autoflowAnalysisStages ( requestID ) VALUES ( $req )" );
  return array( $run, $req );
}

function claim( $db, $action, $who, $stage, $key, $owner = null, $kind = 'desktop' )
{
  $args = array( $stage, $key );
  if ( $action !== 'claim_break' )
    $args[] = $owner;
  if ( in_array( $action, array( 'claim_take', 'claim_takeover' ), true ) )
    $args = array_merge( $args, array( $kind, 'test-host', 'claims_test 1.0' ) );
  $sets = call_proc( $db, $action, $who, $args );
  assert_eq( 1, count( $sets ), "$action returns one result set" );
  $row = $sets[0][0];
  $row['status'] = (int) $row['status'];
  return $row;
}

function stage_value( $stage, $key )
{
  $db = connect( 'app' );
  $map = array( 'analysisFitmen' => array( 'autoflowAnalysisStages', 'requestID' ),
                'analysisABDE'   => array( 'autoflowAnalysisABDEStages', 'autoflowID' ),
                'analysisVelMwl' => array( 'autoflowAnalysisVelMwlStages', 'autoflowID' ) );
  list( $table, $col ) = isset( $map[ $stage ] ) ? $map[ $stage ] : array( 'autoflowStages', 'autoflowID' );
  return q1( $db, "SELECT `$stage` FROM $table WHERE $col = $key" );
}

function expire_claim( $stage, $key )
{
  $v = json_decode( stage_value( $stage, $key ), true );
  $v['expires'] = '2000-01-01 00:00:00';
  $db  = connect( 'app' );
  $val = $db->real_escape_string( json_encode( $v ) );
  if ( $stage === 'analysisFitmen' )
    $db->query( "UPDATE autoflowAnalysisStages SET analysisFitmen = '$val' WHERE requestID = $key" );
  else
    $db->query( "UPDATE autoflowStages SET `$stage` = '$val' WHERE autoflowID = $key" );
}

function test_claim_take_renew_release_on_every_stage()
{
  $db = connect();
  list( $run, $req ) = new_run();
  $stages = array( 'liveUpdate' => $run, 'import' => $run, 'editing' => $run, 'reporting' => $run,
                   'esigning' => $run, 'analysisFitmen' => $req, 'analysisABDE' => $run, 'analysisVelMwl' => $run );
  foreach ( $stages as $stage => $key )
  {
    $owner = uuid();
    $r = claim( $db, 'claim_take', 'analyst', $stage, $key, $owner );
    assert_eq( config_code( 'OK' ), $r['status'], "$stage take" );
    $c = json_decode( stage_value( $stage, $key ), true );
    assert_eq( $owner, $c['owner'], "$stage owner stored" );
    assert_eq( person( 'analyst' )[2], $c['person'], "$stage person" );
    assert_true( is_int( $c['person'] ), "$stage person is a JSON number" );
    assert_eq( 'desktop', $c['kind'], "$stage kind" );

    $r = claim( $db, 'claim_renew', 'analyst', $stage, $key, $owner );
    assert_eq( config_code( 'OK' ), $r['status'], "$stage renew" );

    $r = claim( $db, 'claim_release', 'analyst', $stage, $key, $owner );
    assert_eq( config_code( 'OK' ), $r['status'], "$stage release" );
    assert_eq( 'unknown', stage_value( $stage, $key ), "$stage free after release" );
  }
}

function test_claim_busy_names_the_holder_and_other_owners_are_refused()
{
  $db = connect();
  list( $run ) = new_run();
  $a = uuid();
  $b = uuid();
  claim( $db, 'claim_take', 'analyst', 'esigning', $run, $a );

  $r = claim( $db, 'claim_take', 'analyst2', 'esigning', $run, $b );
  assert_eq( config_code( 'CLAIM_BUSY' ), $r['status'], 'second take' );
  assert_eq( person( 'analyst' )[2], json_decode( $r['holder'], true )['person'], 'busy names the holder' );

  assert_eq( config_code( 'CLAIM_NOT_HELD' ), claim( $db, 'claim_renew', 'analyst2', 'esigning', $run, $b )['status'], 'renew by other' );
  assert_eq( config_code( 'CLAIM_NOT_HELD' ), claim( $db, 'claim_release', 'analyst2', 'esigning', $run, $b )['status'], 'release by other' );
  assert_eq( config_code( 'CLAIM_NOT_HELD' ), claim( $db, 'claim_verify', 'analyst2', 'esigning', $run, $b )['status'], 'verify by other' );
  assert_eq( config_code( 'OK' ), claim( $db, 'claim_verify', 'analyst', 'esigning', $run, $a )['status'], 'verify by holder' );
  assert_eq( $a, json_decode( stage_value( 'esigning', $run ), true )['owner'], 'holder unchanged' );

  // Retaking by the holder refreshes the claim
  assert_eq( config_code( 'OK' ), claim( $db, 'claim_take', 'analyst', 'esigning', $run, $a )['status'], 'retake by holder' );
}

function test_expired_claim_is_taken_over_and_the_stale_holder_refused()
{
  $db = connect();
  list( $run, $req ) = new_run();
  $a = uuid();
  $b = uuid();
  foreach ( array( 'editing' => $run, 'analysisFitmen' => $req ) as $stage => $key )
  {
    claim( $db, 'claim_take', 'analyst', $stage, $key, $a );
    expire_claim( $stage, $key );

    assert_eq( config_code( 'CLAIM_EXPIRED' ), claim( $db, 'claim_take', 'analyst2', $stage, $key, $b )['status'], "$stage take of expired" );
    assert_eq( config_code( 'CLAIM_EXPIRED' ), claim( $db, 'claim_verify', 'analyst', $stage, $key, $a )['status'], "$stage verify of expired" );

    $r = claim( $db, 'claim_takeover', 'analyst2', $stage, $key, $b, 'plugin' );
    assert_eq( config_code( 'OK' ), $r['status'], "$stage takeover" );
    assert_eq( person( 'analyst' )[2], json_decode( $r['holder'], true )['person'], "$stage takeover returns the replaced claim" );

    assert_eq( config_code( 'CLAIM_NOT_HELD' ), claim( $db, 'claim_renew', 'analyst', $stage, $key, $a )['status'], "$stage stale renew" );
    assert_eq( config_code( 'CLAIM_NOT_HELD' ), claim( $db, 'claim_release', 'analyst', $stage, $key, $a )['status'], "$stage stale release" );
    assert_eq( $b, json_decode( stage_value( $stage, $key ), true )['owner'], "$stage new holder kept" );
  }
}

function test_takeover_refuses_an_unexpired_claim()
{
  $db = connect();
  list( $run ) = new_run();
  claim( $db, 'claim_take', 'analyst', 'import', $run, uuid() );
  assert_eq( config_code( 'CLAIM_BUSY' ), claim( $db, 'claim_takeover', 'analyst2', 'import', $run, uuid() )['status'], 'takeover of live claim' );
}

function test_legacy_values_are_held_until_an_administrator_breaks_them()
{
  $db = connect();
  list( $run ) = new_run();
  connect( 'app' )->query( "UPDATE autoflowStages SET reporting = 'STARTED' WHERE autoflowID = $run" );

  $r = claim( $db, 'claim_take', 'analyst', 'reporting', $run, uuid() );
  assert_eq( config_code( 'CLAIM_LEGACY' ), $r['status'], 'take of legacy' );
  assert_eq( 'STARTED', $r['holder'], 'legacy holder named' );
  assert_eq( config_code( 'CLAIM_LEGACY' ), claim( $db, 'claim_takeover', 'analyst', 'reporting', $run, uuid() )['status'], 'takeover of legacy' );

  assert_eq( config_code( 'NOTPERMITTED' ), claim( $db, 'claim_break', 'analyst', 'reporting', $run )['status'], 'break by analyst' );
  assert_eq( 'STARTED', stage_value( 'reporting', $run ), 'unchanged after refused break' );

  $r = claim( $db, 'claim_break', 'admin', 'reporting', $run );
  assert_eq( config_code( 'OK' ), $r['status'], 'break by admin' );
  assert_eq( 'STARTED', $r['holder'], 'break returns what it cleared' );
  assert_eq( 'unknown', stage_value( 'reporting', $run ), 'free after break' );
}

function test_claim_errors_are_failures()
{
  $db = connect();
  list( $run ) = new_run();
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), claim( $db, 'claim_take', 'analyst', 'import', 999999, uuid() )['status'], 'missing run' );
  assert_eq( config_code( 'CLAIM_BAD_STAGE' ), claim( $db, 'claim_take', 'analyst', 'bogus', $run, uuid() )['status'], 'unknown stage' );

  list( $guid ) = person( 'analyst' );
  $sets = multi( $db, "CALL claim_take( '$guid', 'wrong', 'import', $run, '" . uuid() . "', 'desktop', 'h', 'p' )" );
  assert_true( (int) $sets[0][0]['status'] !== config_code( 'OK' ), 'bad password is not a successful claim' );
  assert_eq( 'unknown', stage_value( 'import', $run ), 'nothing written on failure' );
}

function test_claims_inside_a_rolled_back_transaction_leave_nothing()
{
  $db = connect();
  list( $run ) = new_run();
  $db->query( 'START TRANSACTION' );
  claim( $db, 'claim_take', 'analyst', 'esigning', $run, uuid() );
  assert_eq( 1, q1( $db, 'SELECT @@in_transaction' ), 'still inside the caller transaction' );
  $db->query( 'ROLLBACK' );
  assert_eq( 'unknown', stage_value( 'esigning', $run ), 'rolled back' );
}

function test_old_flag_procedures_see_a_claim_as_held()
{
  $db = connect();
  list( $run ) = new_run();
  claim( $db, 'claim_take', 'analyst', 'import', $run, uuid() );
  $sets = call_proc( $db, 'autoflow_import_status', 'analyst2', array( $run ) );
  assert_eq( 0, (int) $sets[0][0]['status'], 'old procedure refuses a claimed stage' );
}

function test_move_to_history_keeps_the_stages_row_with_reporting_completed()
{
  $db = connect();
  list( $run ) = new_run();
  $report = new_report_row( $db );
  $db->query( "INSERT INTO autoflowReportRunState (autoflowID, reportID) VALUES ($run, $report)" );
  $r = call_proc( $db, 'new_autoflow_history_record', 'analyst', array( $run ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'history copy' );
  $r = call_proc( $db, 'delete_autoflow_record_by_id', 'analyst', array( $run ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'live delete' );

  assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM autoflow WHERE ID = $run" ), 'live row gone' );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM autoflowHistory WHERE ID = $run" ), 'history row' );
  assert_eq( 'COMPLETED', stage_value( 'reporting', $run ), 'stages row kept, reporting completed' );
  assert_eq( 'unknown', stage_value( 'esigning', $run ), 'esigning stays free' );

  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM autoflowReportRunState WHERE autoflowID = $run AND reportID = $report" ), 'archived report state kept' );

  // Signing an archived run's report can take the claim under the kept run lock
  assert_eq( config_code( 'OK' ), claim( $db, 'claim_take', 'analyst', 'esigning', $run, uuid() )['status'], 'esigning claim on a history run' );
}

function test_deleting_a_run_removes_its_stages_row()
{
  $db = connect();
  list( $run ) = new_run();
  call_proc( $db, 'delete_autoflow_record_by_id', 'analyst', array( $run ) );
  assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM autoflow WHERE ID = $run" ), 'run gone' );
  assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM autoflowStages WHERE autoflowID = $run" ), 'stages row gone with it' );
}

function test_another_user_cannot_use_a_claim_owner_id()
{
  $db = connect();
  list( $run ) = new_run();
  $a = uuid();
  claim( $db, 'claim_take', 'analyst', 'esigning', $run, $a );
  $r = claim( $db, 'claim_take', 'analyst2', 'esigning', $run, uuid() );
  assert_eq( config_code( 'CLAIM_BUSY' ), $r['status'], 'busy' );
  $holder = json_decode( $r['holder'], true );
  assert_true( !isset( $holder['owner'] ), 'the holder is named without its owner ID' );
  assert_eq( person( 'analyst' )[2], $holder['person'], 'the holder is named by person' );

  // Even knowing the owner ID, another person cannot release, renew or verify the claim
  foreach ( array( 'claim_release', 'claim_renew', 'claim_verify' ) as $p )
    assert_eq( config_code( 'CLAIM_NOT_HELD' ), claim( $db, $p, 'analyst2', 'esigning', $run, $a )['status'], "$p by another person" );
  assert_eq( $a, json_decode( stage_value( 'esigning', $run ), true )['owner'], 'still held' );
  assert_eq( config_code( 'OK' ), claim( $db, 'claim_release', 'analyst', 'esigning', $run, $a )['status'], 'the holder releases' );
}

// Session settings a caller can change, each with the zone they leave in place.
function clock_sessions()
{
  return array( "SET time_zone = 'SYSTEM'", "SET time_zone = '+00:00'", "SET time_zone = '+13:00'",
                "SET time_zone = '-12:00'", "SET time_zone = 'America/New_York'",
                "SET time_zone = 'Europe/London'", "SET time_zone = 'Australia/Lord_Howe'",
                "SET time_zone = 'Asia/Kolkata'" );
}

function test_claim_clock_ignores_session_time_zone_and_timestamp()
{
  $db = connect();
  foreach ( clock_sessions() as $set )
  {
    $db->query( $set );
    $zone = q1( $db, 'SELECT @@session.time_zone' );
    foreach ( array( 'DEFAULT', 'UNIX_TIMESTAMP( \'2000-01-01 00:00:00\' )', 'UNIX_TIMESTAMP( \'2100-01-01 00:00:00\' )' ) as $ts )
    {
      $db->query( 'SET timestamp = DEFAULT' );
      $db->query( "SET time_zone = '+00:00'" );
      $real = q1( $db, 'SELECT SYSDATE()' );
      $db->query( $set );
      $db->query( "SET timestamp = $ts" );
      $clock = q1( $db, 'SELECT claim_clock_utc()' );
      assert_true( abs( strtotime( $clock . ' UTC' ) - strtotime( $real . ' UTC' ) ) <= 2, "$set / $ts: $clock is not the real UTC time $real" );
      assert_eq( $zone, q1( $db, 'SELECT @@session.time_zone' ), "$set / $ts: the caller's zone is put back" );
    }
    $db->query( 'SET timestamp = DEFAULT' );
  }
}

function test_claims_are_issued_and_expire_on_the_real_clock_whatever_the_session_says()
{
  foreach ( clock_sessions() as $n => $set )
  {
    $db = connect();
    list( $run ) = new_run();
    $owner = uuid();
    $db->query( $set );
    // A clock set far into the past or future must not change the issued times.
    $db->query( 'SET timestamp = UNIX_TIMESTAMP( ' . ( $n % 2 ? "'2000-01-01 00:00:00'" : "'2100-01-01 00:00:00'" ) . ' )' );
    assert_eq( config_code( 'OK' ), claim( $db, 'claim_take', 'analyst', 'import', $run, $owner )['status'], "$set take" );
    $v    = json_decode( stage_value( 'import', $run ), true );
    $real = strtotime( q1( connect(), 'SELECT claim_clock_utc()' ) . ' UTC' );
    assert_true( abs( strtotime( $v['since'] . ' UTC' ) - $real ) <= 2, "$set: issued time is the real UTC time" );
    assert_true( abs( strtotime( $v['expires'] . ' UTC' ) - $real - 300 ) <= 2, "$set: expiry is the lifetime after the real time" );

    // Renewal moves expiry from the real clock too.
    assert_eq( config_code( 'OK' ), claim( $db, 'claim_renew', 'analyst', 'import', $run, $owner )['status'], "$set renew" );
    $v = json_decode( stage_value( 'import', $run ), true );
    assert_true( abs( strtotime( $v['expires'] . ' UTC' ) - $real - 300 ) <= 3, "$set: renewed expiry" );

    // Moving the caller's clock a day ahead does not expire it for another caller.
    $db->query( 'SET timestamp = UNIX_TIMESTAMP() + 86400' );
    assert_eq( config_code( 'CLAIM_BUSY' ), claim( $db, 'claim_takeover', 'analyst2', 'import', $run, uuid() )['status'], "$set: a clock moved ahead does not expire a live claim" );

    // Moving it a day back does not revive an expired one.
    expire_claim( 'import', $run );
    $db->query( 'SET timestamp = UNIX_TIMESTAMP() - 86400' );
    assert_eq( config_code( 'CLAIM_EXPIRED' ), claim( $db, 'claim_take', 'analyst2', 'import', $run, uuid() )['status'], "$set: a clock moved back does not revive an expired claim" );
    $db->close();
  }
}

function test_claim_expiry_boundary_is_exact()
{
  $db = connect();
  list( $run ) = new_run();
  $a = uuid();
  claim( $db, 'claim_take', 'analyst', 'import', $run, $a );
  $set = function ( $offset ) use ( $run )
  {
    $app = connect( 'app' );
    $v   = json_decode( stage_value( 'import', $run ), true );
    $v['expires'] = q1( $app, "SELECT DATE_FORMAT( claim_clock_utc() + INTERVAL $offset SECOND, '%Y-%m-%d %H:%i:%s' )" );
    $val = $app->real_escape_string( json_encode( $v ) );
    $app->query( "UPDATE autoflowStages SET `import` = '$val' WHERE autoflowID = $run" );
  };
  // One second after the clock: live.  The clock itself, or earlier: expired.
  $set( 2 );
  assert_eq( 1, (int) q1( $db, "SELECT NOT claim_is_expired( ( SELECT `import` FROM autoflowStages WHERE autoflowID = $run ) )" ), 'two seconds ahead is live' );
  $set( 0 );
  usleep( 1100000 );
  assert_eq( 1, (int) q1( $db, "SELECT claim_is_expired( ( SELECT `import` FROM autoflowStages WHERE autoflowID = $run ) )" ), 'the clock reading at or past expires is expired' );
  $set( -1 );
  assert_eq( 1, (int) q1( $db, "SELECT claim_is_expired( ( SELECT `import` FROM autoflowStages WHERE autoflowID = $run ) )" ), 'one second behind is expired' );
}

function test_administrator_can_recover_an_interrupted_signature()
{
  list( $run ) = new_run();
  $db = connect();
  connect( 'app' )->query( "UPDATE autoflowStages SET esigning = 'STARTED' WHERE autoflowID = $run" );
  assert_eq( config_code( 'NOTPERMITTED' ), claim( $db, 'claim_break', 'analyst', 'esigning', $run )['status'], 'requires admin' );
  $db->begin_transaction();
  $r = claim( $db, 'claim_break', 'admin', 'esigning', $run );
  assert_eq( config_code( 'OK' ), $r['status'], 'admin clears the interrupted signature' );
  assert_eq( 'STARTED', $r['holder'], 'only commit after checking the previous holder' );
  $db->rollback();
  assert_eq( 'STARTED', stage_value( 'esigning', $run ), 'rollback preserves the previous holder' );
  $db->begin_transaction();
  $r = claim( $db, 'claim_break', 'admin', 'esigning', $run );
  assert_eq( 'STARTED', $r['holder'], 'expected legacy flag' );
  $db->commit();
  assert_eq( 'unknown', stage_value( 'esigning', $run ), 'available to the next signer' );
}
