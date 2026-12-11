<?php
// Atomic GMP run creation and failed-run reset (save_gmp_run, reset_gmp_run, gmp_run_capabilities).
// Run with: php tests/run.php test_gr_
//
// The tests use their own database, loaded from this checkout plus tests/fixtures/gmprun_hooks.sql
// (observation and failure injection, test only). The existing procedure sequence the desktop runs today
// is the oracle: the same inputs through it and through the new calls must leave the same rows, and the
// same people must be accepted and refused. Account and database names are unique to this file.

function gr_name()
{
  return cfg( 'db' ) . '_gr';
}

function gr_logins()
{
  return array( 'app'     => array( 'us3t_gr_app',     'gr-app-pw' ),
                'reader'  => array( 'us3t_gr_reader',  'gr-reader-pw' ),
                'fixture' => array( 'us3t_gr_fixture', 'gr-fixture-pw' ),
                'legacy'  => array( 'us3t_gr_legacy',  'gr-legacy-pw' ) );
}

function gr_allowlist()
{
  return array( 'validate_user', 'gmp_run_capabilities', 'save_gmp_run', 'reset_gmp_run' );
}

function gr_connect( $who = 'app' )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), gr_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = gr_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, gr_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, level, activated
function gr_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2, 1 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2, 1 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3, 1 ),
    'low'   => array( '00000000-0000-4000-8000-000000000005', 'low-pw', 5, 1, 1 ),
    'off'   => array( '00000000-0000-4000-8000-000000000006', 'off-pw', 6, 2, 0 ),
  );
}

function gr_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = gr_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/gmprun_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  foreach ( gr_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), {$p[4]},
                            {$p[3]}, 'NONE', '$who' )" );
  foreach ( gr_logins() as $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . gr_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . gr_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . gr_logins()['legacy'][0] . "'@'%'" );
  foreach ( gr_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . gr_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . gr_name() . '`' );
    foreach ( gr_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function gr_tables()
{
  return array( 'autoflow', 'autoflowHistory', 'autoflowStages', 'autoflowGMPReportEsign', 'autoflowStatus',
                'autoflowAnalysisABDE', 'autoflowAnalysisABDEStages', 'autoflowAnalysisVelMwl',
                'autoflowAnalysisVelMwlStages', 'autoflowIntensity', 'autoflowFailed', 'autoflowAnalysis',
                'autoflowAnalysisHistory', 'autoflowModelsLink', 'autoflowReport', 'autoflowReportRunState',
                'operationRecord', 'gr_obs', 'gr_fail' );
}

function gr_seed()
{
  gr_boot();
  $f = gr_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( gr_tables() as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->close();
}

function gr_json( $v )
{
  return json_encode( $v, JSON_UNESCAPED_SLASHES );
}

function gr_call( $db, $proc, $who, $args = array() )
{
  $p   = gr_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

// The call text with a person's credentials; $cred overrides the password
function gr_sql( $db, $proc, $who, $key, $payload, $version = 1, $cred = null )
{
  $p = gr_people()[ $who ];
  return "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                   array( $p[0], $cred ?: $p[1], $version, $key, is_array( $payload ) ? gr_json( $payload ) : $payload ) ) ) . ')';
}

function gr_run( $db, $proc, $who, $key, $payload, $version = 1, $cred = null )
{
  $sets = multi( $db, gr_sql( $db, $proc, $who, $key, $payload, $version, $cred ) );
  assert_eq( 1, count( $sets ), "$proc returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$proc returns one row" );
  return $sets[0][0];
}

function gr_create( $db, $who, $key, $payload, $version = 1, $cred = null )
{
  return gr_run( $db, 'save_gmp_run', $who, $key, $payload, $version, $cred );
}

function gr_reset( $db, $who, $key, $payload, $version = 1, $cred = null )
{
  return gr_run( $db, 'reset_gmp_run', $who, $key, $payload, $version, $cred );
}

// ---- Create payloads ----

function gr_run_fields( $variant, $over = array() )
{
  $common = array( 'protname' => 'Prot A', 'cellchnum' => '2 cells', 'triplenum' => '1 / A / 260', 'duration' => 3600,
                   'runname' => 'run-gr', 'invid' => 2, 'label' => 'Lbl', 'aprofileguid' => '11111111-2222-4333-8444-555555555555',
                   'operatorid' => 2, 'exptype' => 'VELOCITY' );
  if ( $variant === 'instrument' )
    $f = array_merge( $common, array( 'expid' => 7, 'optimaname' => 'Optima 1', 'gmprun' => 'YES' ) );
  elseif ( $variant === 'datadisk' )
    $f = array_merge( $common, array( 'gmprun' => 'YES', 'datapath' => '/data/disk', 'optimaname' => 'dataDisk', 'datasource' => 'dataDiskAUC' ) );
  else
    $f = array_merge( $common, array( 'expid' => 7, 'optimaname' => 'Optima 1', 'datapath' => '/data/dev', 'datasource' => 'INSTRUMENT',
                                      'status' => 'EDITING', 'filenameprotdev' => 'f.auc' ) );
  return array_merge( $f, $over );
}

function gr_review()
{
  return array( 'name' => 'Prot A', 'operators' => '["1. Op"]', 'reviewers' => '["2. Rev"]', 'approvers' => '["3. App"]',
                'smes' => '["4. Sme"]', 'log' => '{"Created by":[{"Person":"2. Test, alice"}]}' );
}

function gr_shape( $variant = 'instrument', $exptype = 'VELOCITY', $review = true, $over = array() )
{
  $s = array( 'variant' => $variant, 'run' => gr_run_fields( $variant, array( 'exptype' => $exptype ) ),
              'review' => $review ? gr_review() : null,
              'status_json' => $review ? '{"Person":[{"ID":"2"}],"Comment":"first"}' : null,
              'abde_etype' => ( $review && $exptype === 'ABDE' ) ? 'SWL' : null,
              'history_id' => $variant === 'protdev' ? 100 : null );
  return array_merge( $s, $over );
}

// ---- State ----

function gr_state()
{
  $reader = gr_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $state = array();
  foreach ( gr_tables() as $t )
    if ( $t !== 'gr_obs' && $t !== 'gr_fail' )
      $state[ $t ] = q( $reader, "SELECT * FROM `$t` ORDER BY 1, 2" );
  $reader->close();
  return $state;
}

function gr_count( $sql )
{
  $reader = gr_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $n = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

function gr_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = gr_connect( 'fixture' );
  $f->query( "INSERT INTO gr_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function gr_disarm()
{
  $f = gr_connect( 'fixture' );
  $f->query( 'DELETE FROM gr_fail' );
  $f->close();
}

// The rows of one run with run-specific values removed, for comparing two runs
function gr_normalize( $rows, $drop = array() )
{
  $skip = array_merge( array( 'ID', 'autoflowID', 'created', 'createdGMPrunts', 'channelDecisionsTs', 'requestID',
                              'reportID', 'autoflowAnalysisID', 'rowVersion', 'rowUpdatedAt', 'rowUpdatedBy', 'rowUpdatedVia',
                              'createTime', 'updateTime', 'stageSubmitTime' ), $drop );
  $out = array();
  foreach ( $rows as $r )
  {
    foreach ( $skip as $k )
      unset( $r[ $k ] );
    $out[] = $r;
  }
  return $out;
}

function gr_snapshot( $run, $extra = array() )
{
  $reader = gr_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $snap = array();
  $row  = q( $reader, "SELECT * FROM autoflow WHERE ID = $run" );
  if ( $row )
  {
    $r = $row[0];
    $r['gmpReviewID'] = $r['gmpReviewID'] === null ? null
                      : ( (int) $r['gmpReviewID'] === (int) q1( $reader, "SELECT ID FROM autoflowGMPReportEsign WHERE autoflowID = $run" ) ? 'linked' : 'wrong' );
    $r['statusID']    = $r['statusID'] === null ? null
                      : ( (int) $r['statusID'] === (int) q1( $reader, "SELECT ID FROM autoflowStatus WHERE autoflowID = $run" ) ? 'linked' : 'wrong' );
    $snap['autoflow'] = gr_normalize( array( $r ) );
  }
  else
    $snap['autoflow'] = array();
  foreach ( array( 'autoflowStages', 'autoflowGMPReportEsign', 'autoflowStatus', 'autoflowAnalysisABDE', 'autoflowAnalysisABDEStages',
                   'autoflowAnalysisVelMwl', 'autoflowAnalysisVelMwlStages', 'autoflowIntensity', 'autoflowFailed',
                   'autoflowAnalysis', 'autoflowAnalysisHistory', 'autoflowModelsLink' ) as $t )
    $snap[ $t ] = gr_normalize( q( $reader, "SELECT * FROM `$t` WHERE autoflowID = $run ORDER BY 1" ) );
  $snap['autoflowHistory'] = gr_normalize( q( $reader, "SELECT * FROM autoflowHistory WHERE ID = $run" ) );
  foreach ( $extra as $rid )
    $snap["report$rid"] = gr_normalize( q( $reader, "SELECT * FROM autoflowReport WHERE reportID = $rid" ) );
  $reader->close();
  return $snap;
}

// ---- The existing sequence, as the desktop runs it ----

function gr_last( $db )
{
  return (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
}

function gr_legacy_create( $db, $who, $s )
{
  $r  = $s['run'];
  $v  = $s['variant'];
  gr_call( $db, 'set_autoflow_auto_increment', $who, array( gr_name() ) );
  if ( $v === 'instrument' )
    $sets = gr_call( $db, 'add_autoflow_record', $who, array( $r['protname'], $r['cellchnum'], $r['triplenum'], $r['duration'], $r['runname'],
                     $r['expid'], $r['optimaname'], $r['invid'], $r['label'], $r['gmprun'], $r['aprofileguid'], $r['operatorid'], $r['exptype'] ) );
  elseif ( $v === 'datadisk' )
    $sets = gr_call( $db, 'add_autoflow_record_datadisk', $who, array( $r['protname'], $r['cellchnum'], $r['triplenum'], $r['duration'], $r['runname'],
                     $r['invid'], $r['label'], $r['gmprun'], $r['aprofileguid'], $r['operatorid'], $r['exptype'], $r['datapath'], $r['optimaname'], $r['datasource'] ) );
  else
    $sets = gr_call( $db, 'add_autoflow_record_dev', $who, array( $r['protname'], $r['cellchnum'], $r['triplenum'], $r['duration'], $r['runname'],
                     $r['expid'], $r['optimaname'], $r['invid'], $r['label'], $r['aprofileguid'], $r['operatorid'], $r['exptype'], $r['datapath'],
                     $r['datasource'], $r['status'], $r['filenameprotdev'] ) );
  if ( (int) $sets[0][0]['status'] !== 0 )
    return array( 'status' => (int) $sets[0][0]['status'] );
  $run = gr_last( $db );
  gr_call( $db, 'add_autoflow_stages_record', $who, array( $run ) );
  if ( $v === 'protdev' )
    gr_call( $db, 'mark_autoflowHistoryDevRun_Processed', $who, array( $s['history_id'] ) );
  if ( $s['review'] !== null )
  {
    $rv = $s['review'];
    gr_call( $db, 'new_gmp_review_record', $who, array( $run, $rv['name'], $rv['operators'], $rv['reviewers'], $rv['approvers'], $rv['smes'], $rv['log'] ) );
    $review = gr_last( $db );
    gr_call( $db, 'update_autoflow_with_gmpReviewID', $who, array( $run, $review ) );
    $p = gr_people()[ $who ];
    $status = (int) q1( $db, 'SELECT new_autoflowStatusGMPCreate_record(' . implode( ', ', array_map( function ( $x ) use ( $db ) { return sql_literal( $db, $x ); },
                        array( $p[0], $p[1], $run, $s['status_json'] ) ) ) . ')' );
    gr_call( $db, 'update_autoflow_with_statusID', $who, array( $run, $status ) );
    if ( $r['exptype'] === 'ABDE' )
    {
      q1( $db, 'SELECT new_autoflowAnalysisABDE_record(' . implode( ', ', array_map( function ( $x ) use ( $db ) { return sql_literal( $db, $x ); },
                  array( $p[0], $p[1], $run, $s['abde_etype'] ) ) ) . ')' );
      gr_call( $db, 'new_autoflowAnalyisABDEstages_record', $who, array( $run ) );
    }
    elseif ( $r['exptype'] === 'VELOCITY-MWL' )
    {
      q1( $db, 'SELECT new_autoflowAnalysisVelMwl_record(' . implode( ', ', array_map( function ( $x ) use ( $db ) { return sql_literal( $db, $x ); },
                  array( $p[0], $p[1], $run ) ) ) . ')' );
      gr_call( $db, 'new_autoflowAnalyisVelMwlStages_record', $who, array( $run ) );
    }
  }
  return array( 'status' => 0, 'run' => $run );
}

function gr_seed_history( $id = 100 )
{
  $f = gr_connect( 'fixture' );
  $f->query( "INSERT INTO autoflowHistory ( ID, protName, runName, status, gmpRun, expType, devRecord )
              VALUES ( $id, 'parent', 'parent-run', 'E-SIGNATURES', 'YES', 'VELOCITY', 'YES' )" );
  $f->close();
}

// ---------------------------------------------------------------------------------------------
// Capabilities and the application login
// ---------------------------------------------------------------------------------------------

function test_gr_capabilities_list_both_operations()
{
  gr_seed();
  $db   = gr_connect();
  $rows = gr_call( $db, 'gmp_run_capabilities', 'alice' )[0];
  $ops  = array();
  foreach ( $rows as $r )
    $ops[] = $r['outcome'] . ':' . $r['operation'] . ':' . $r['contract_version'];
  sort( $ops );
  assert_eq( array( 'OK:reset_gmp_run:1', 'OK:save_gmp_run:1' ), $ops );

  $p    = gr_people()['alice'];
  $bad  = multi( $db, 'CALL gmp_run_capabilities(' . sql_literal( $db, $p[0] ) . ", 'wrong')" )[0];
  assert_eq( 'NOT_PERMITTED', $bad[0]['outcome'], 'bad credentials' );
  assert_eq( null, $bad[0]['operation'] );
}

// ---------------------------------------------------------------------------------------------
// Create: the rows, against the existing sequence
// ---------------------------------------------------------------------------------------------

function gr_shapes()
{
  return array(
    'instrument velocity, no review'    => gr_shape( 'instrument', 'VELOCITY', false ),
    'instrument velocity, review'       => gr_shape( 'instrument', 'VELOCITY', true ),
    'instrument ABDE, review'           => gr_shape( 'instrument', 'ABDE', true ),
    'instrument velocity-mwl, review'   => gr_shape( 'instrument', 'VELOCITY-MWL', true ),
    'datadisk velocity, review'         => gr_shape( 'datadisk', 'VELOCITY', true ),
    'datadisk ABDE, no review'          => gr_shape( 'datadisk', 'ABDE', false ),
    'protdev velocity, review'          => gr_shape( 'protdev', 'VELOCITY', true ),
    'protdev velocity-mwl, review'      => gr_shape( 'protdev', 'VELOCITY-MWL', true ),
    'protdev ABDE, no review'           => gr_shape( 'protdev', 'ABDE', false ),
  );
}

function test_gr_create_leaves_the_rows_the_existing_sequence_leaves()
{
  $n = 0;
  foreach ( gr_shapes() as $label => $s )
  {
    gr_seed();
    gr_seed_history();
    $legacy = gr_connect( 'legacy' );
    $old    = gr_legacy_create( $legacy, 'alice', $s );
    assert_eq( 0, $old['status'], "$label: legacy sequence" );
    $oldSnap = gr_snapshot( $old['run'] );
    $oldHist = q( $legacy, 'SELECT devRecord FROM autoflowHistory WHERE ID = 100' );

    // Reset the parent so the new call does the marking itself
    $f = gr_connect( 'fixture' );
    $f->query( "UPDATE autoflowHistory SET devRecord = 'YES' WHERE ID = 100" );
    $f->close();

    $key = uuid();
    $r   = gr_create( gr_connect(), 'alice', $key, $s );
    assert_eq( 'SAVED', $r['outcome'], "$label: save" );
    assert_true( (int) $r['autoflow_id'] > (int) $old['run'], "$label: a new run ID" );
    assert_eq( $oldSnap, gr_snapshot( $r['autoflow_id'] ), "$label: same rows as the existing sequence" );
    assert_eq( $oldHist, q( $legacy, 'SELECT devRecord FROM autoflowHistory WHERE ID = 100' ), "$label: parent marking" );
    assert_eq( $s['review'] !== null, $r['gmp_review_id'] !== null, "$label: review id returned" );
    assert_eq( $s['review'] !== null, $r['status_id'] !== null, "$label: status id returned" );
    if ( $r['gmp_review_id'] !== null )
    {
      assert_eq( (int) $r['gmp_review_id'], gr_count( "SELECT gmpReviewID FROM autoflow WHERE ID = {$r['autoflow_id']}" ), "$label: review link" );
      assert_eq( (int) $r['status_id'], gr_count( "SELECT statusID FROM autoflow WHERE ID = {$r['autoflow_id']}" ), "$label: status link" );
    }
    $n++;
  }
  assert_eq( 9, $n, 'shapes compared' );
}

function test_gr_create_raises_the_counter_above_the_history()
{
  gr_seed();
  gr_seed_history( 500 );
  $r = gr_create( gr_connect(), 'alice', uuid(), gr_shape( 'instrument', 'VELOCITY', false ) );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_true( (int) $r['autoflow_id'] > 500, 'run ID ' . $r['autoflow_id'] . ' is above the history' );
}

function test_gr_retry_with_the_same_key_returns_the_first_result()
{
  gr_seed();
  $db  = gr_connect();
  $key = uuid();
  $s   = gr_shape( 'instrument', 'ABDE', true );
  $one = gr_create( $db, 'alice', $key, $s );
  assert_eq( 'SAVED', $one['outcome'] );
  $before = gr_state();
  $two = gr_create( $db, 'alice', $key, $s );
  assert_eq( 'REPLAYED', $two['outcome'] );
  assert_eq( array( $one['autoflow_id'], $one['gmp_review_id'], $one['status_id'] ), array( $two['autoflow_id'], $two['gmp_review_id'], $two['status_id'] ), 'same identity' );
  assert_eq( $before, gr_state(), 'nothing written by the replay' );
  assert_eq( 1, gr_count( 'SELECT COUNT(*) FROM autoflow' ), 'one run' );

  // A new key is a new run
  assert_eq( 'SAVED', gr_create( $db, 'alice', uuid(), $s )['outcome'], 'another request' );
  assert_eq( 2, gr_count( 'SELECT COUNT(*) FROM autoflow' ) );
}

function test_gr_same_key_with_other_contents_or_person_conflicts()
{
  gr_seed();
  $db  = gr_connect();
  $key = uuid();
  $s   = gr_shape( 'instrument', 'VELOCITY', true );
  assert_eq( 'SAVED', gr_create( $db, 'alice', $key, $s )['outcome'] );
  $before = gr_state();
  $cases = array(
    'changed run field'  => array_merge( $s, array( 'run' => array_merge( $s['run'], array( 'runname' => 'other' ) ) ) ),
    'changed review'     => array_merge( $s, array( 'review' => array_merge( $s['review'], array( 'log' => '{}' ) ) ) ),
    'changed status'     => array_merge( $s, array( 'status_json' => '{}' ) ),
    'no review'          => gr_shape( 'instrument', 'VELOCITY', false ),
    'other variant'      => gr_shape( 'datadisk', 'VELOCITY', true ),
  );
  foreach ( $cases as $label => $c )
    assert_eq( 'KEY_CONFLICT', gr_create( $db, 'alice', $key, $c )['outcome'], $label );
  assert_eq( 'KEY_CONFLICT', gr_create( $db, 'carol', $key, $s )['outcome'], 'another person' );
  assert_eq( $before, gr_state(), 'state unchanged by the conflicts' );
  // A reset with the same key is not the create
  $rk = gr_reset( $db, 'alice', $key, gr_reset_payload( 1 ) );
  assert_eq( 'KEY_CONFLICT', $rk['outcome'], 'key used for another kind' );
}

// ---------------------------------------------------------------------------------------------
// Create: refusals leave nothing
// ---------------------------------------------------------------------------------------------

function test_gr_invalid_requests_are_refused_and_change_nothing()
{
  gr_seed();
  gr_seed_history();
  $db   = gr_connect();
  $base = gr_shape( 'instrument', 'ABDE', true );
  $dev  = gr_shape( 'protdev', 'VELOCITY', true );
  $withRun = function ( $s, $over, $drop = array() ) {
    $run = array_merge( $s['run'], $over );
    foreach ( $drop as $d )
      unset( $run[ $d ] );
    return array_merge( $s, array( 'run' => $run ) );
  };
  $cases = array(
    'unknown member'           => array_merge( $base, array( 'extra' => 1 ) ),
    'missing member'           => array_diff_key( $base, array( 'abde_etype' => 1 ) ),
    'bad variant'              => array_merge( $base, array( 'variant' => 'other' ) ),
    'run not an object'        => array_merge( $base, array( 'run' => 5 ) ),
    'run member missing'       => $withRun( $base, array(), array( 'label' ) ),
    'run member unknown'       => $withRun( $base, array( 'bogus' => 'x' ) ),
    'duration as text'         => $withRun( $base, array( 'duration' => 'long' ) ),
    'name as number'           => $withRun( $base, array( 'protname' => 5 ) ),
    'bad exptype'              => $withRun( $base, array( 'exptype' => 'MC' ) ),
    'bad gmprun'               => $withRun( $base, array( 'gmprun' => 'MAYBE' ) ),
    'review without status'    => array_merge( $base, array( 'status_json' => null ) ),
    'status without review'    => array_merge( $base, array( 'review' => null ) ),
    'review member missing'    => array_merge( $base, array( 'review' => array_diff_key( gr_review(), array( 'log' => 1 ) ) ) ),
    'review member not text'   => array_merge( $base, array( 'review' => array_merge( gr_review(), array( 'log' => 3 ) ) ) ),
    'ABDE without etype'       => array_merge( $base, array( 'abde_etype' => null ) ),
    'bad etype'                => array_merge( $base, array( 'abde_etype' => 'XXX' ) ),
    'history on an instrument' => array_merge( $base, array( 'history_id' => 100 ) ),
    'protdev without history'  => array_merge( $dev, array( 'history_id' => null ) ),
    'protdev bad status'       => $withRun( $dev, array( 'status' => 'NOPE' ) ),
    'datadisk bad source'      => $withRun( gr_shape( 'datadisk' ), array( 'datasource' => 'tape' ) ),
  );
  $before = gr_state();
  foreach ( $cases as $label => $c )
    assert_eq( 'INVALID_PAYLOAD', gr_create( $db, 'alice', uuid(), $c )['outcome'], $label );
  assert_eq( 'INVALID_PAYLOAD', gr_create( $db, 'alice', 'not-a-guid', $base )['outcome'], 'bad key' );
  assert_eq( 'INVALID_PAYLOAD', gr_create( $db, 'alice', uuid(), '{not json' )['outcome'], 'not JSON' );
  assert_eq( 'INVALID_PAYLOAD', gr_create( $db, 'alice', uuid(), '[1]' )['outcome'], 'not an object' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', gr_create( $db, 'alice', uuid(), $base, 2 )['outcome'], 'contract 2' );
  assert_eq( $before, gr_state(), 'state unchanged' );
}

function test_gr_protdev_needs_its_parent_and_marks_it()
{
  gr_seed();
  $db = gr_connect();
  $s  = gr_shape( 'protdev', 'VELOCITY', true );
  assert_eq( 'NOT_FOUND', gr_create( $db, 'alice', uuid(), $s )['outcome'], 'no parent' );
  assert_eq( 0, gr_count( 'SELECT COUNT(*) FROM autoflow' ), 'no run' );
  assert_eq( 0, gr_count( 'SELECT COUNT(*) FROM operationRecord' ), 'key not kept' );
  gr_seed_history();
  assert_eq( 'SAVED', gr_create( $db, 'alice', uuid(), $s )['outcome'], 'with the parent' );
  assert_eq( 'Processed', q1( gr_connect( 'reader' ), 'SELECT devRecord FROM autoflowHistory WHERE ID = 100' ), 'parent marked' );
}

function test_gr_the_standalone_entries_refuse_an_active_transaction()
{
  gr_seed();
  $db = gr_connect();
  $db->query( 'START TRANSACTION' );
  q( $db, 'SELECT 1' );
  assert_eq( 'TRANSACTION_ACTIVE', gr_create( $db, 'alice', uuid(), gr_shape() )['outcome'], 'create' );
  assert_eq( 'TRANSACTION_ACTIVE', gr_reset( $db, 'alice', uuid(), gr_reset_payload( 1 ) )['outcome'], 'reset' );
  $db->query( 'ROLLBACK' );
  assert_eq( 0, gr_count( 'SELECT COUNT(*) FROM autoflow' ), 'nothing written' );
}

// ---------------------------------------------------------------------------------------------
// Permissions: the same people as the existing procedures
// ---------------------------------------------------------------------------------------------

function test_gr_the_same_people_are_accepted_as_by_the_existing_procedures()
{
  gr_seed();
  gr_seed_history();
  $legacy = gr_connect( 'legacy' );
  $db     = gr_connect();
  $s      = gr_shape( 'instrument', 'VELOCITY', false );
  $accepted = 0;
  $n        = 0;
  foreach ( array_merge( array_keys( gr_people() ), array( 'bad password', 'unknown person', 'empty password' ) ) as $who )
  {
    $name = isset( gr_people()[ $who ] ) ? $who : 'alice';
    $cred = $who === 'bad password' ? 'wrong' : ( $who === 'empty password' ? '' : null );
    $guid = $who === 'unknown person' ? '99999999-0000-4000-8000-000000000000' : gr_people()[ $name ][0];
    $pw   = $cred !== null ? $cred : gr_people()[ $name ][1];

    $r = $s['run'];
    $oldStatus = (int) multi( $legacy, 'CALL add_autoflow_record(' . implode( ', ', array_map( function ( $x ) use ( $legacy ) { return sql_literal( $legacy, $x ); },
                  array( $guid, $pw, $r['protname'], $r['cellchnum'], $r['triplenum'], $r['duration'], $r['runname'], $r['expid'], $r['optimaname'],
                         $r['invid'], $r['label'], $r['gmprun'], $r['aprofileguid'], $r['operatorid'], $r['exptype'] ) ) ) . ')' )[0][0]['status'];
    $ok  = $oldStatus === 0;
    $new = multi( $db, 'CALL save_gmp_run(' . implode( ', ', array_map( function ( $x ) use ( $db ) { return sql_literal( $db, $x ); },
                  array( $guid, $pw, 1, uuid(), gr_json( $s ) ) ) ) . ')' )[0][0]['outcome'];
    assert_eq( $ok ? 'SAVED' : 'NOT_PERMITTED', $new, "$who: create decision" );

    $oldReset = (int) multi( $legacy, 'CALL autoflow_stages_revert(' . implode( ', ', array_map( function ( $x ) use ( $legacy ) { return sql_literal( $legacy, $x ); },
                  array( $guid, $pw, 1 ) ) ) . ')' )[0][0]['status'];
    $newReset = multi( $db, 'CALL reset_gmp_run(' . implode( ', ', array_map( function ( $x ) use ( $db ) { return sql_literal( $db, $x ); },
                  array( $guid, $pw, 1, uuid(), gr_json( gr_reset_payload( 1 ) ) ) ) ) . ')' )[0][0]['outcome'];
    // Run 1 exists after the first accepted create above; the decision under test is the person's
    assert_eq( $oldReset === 0 ? true : false, $newReset !== 'NOT_PERMITTED', "$who: reset decision" );
    $n++;
    $accepted += $ok ? 1 : 0;
  }
  assert_true( $accepted > 0 && $accepted < $n, 'the matrix holds accepted and refused people' );
}

// ---------------------------------------------------------------------------------------------
// Create: rollback by failure injection, then a clean retry
// ---------------------------------------------------------------------------------------------

function gr_failure_arms( $s )
{
  $arms = array( array( 'autoflow', 1 ), array( 'autoflowStages', 1 ), array( 'operationRecord', 1 ), array( 'operationRecord', 2 ) );
  if ( $s['variant'] === 'protdev' )
    $arms[] = array( 'autoflowHistory', 1 );
  if ( $s['review'] !== null )
  {
    $arms = array_merge( $arms, array( array( 'autoflowGMPReportEsign', 1 ), array( 'autoflow', 2 ), array( 'autoflowStatus', 1 ), array( 'autoflow', 3 ) ) );
    if ( $s['run']['exptype'] === 'ABDE' )
      $arms = array_merge( $arms, array( array( 'autoflowAnalysisABDE', 1 ), array( 'autoflowAnalysisABDEStages', 1 ) ) );
    if ( $s['run']['exptype'] === 'VELOCITY-MWL' )
      $arms = array_merge( $arms, array( array( 'autoflowAnalysisVelMwl', 1 ), array( 'autoflowAnalysisVelMwlStages', 1 ) ) );
  }
  return $arms;
}

function test_gr_a_failure_at_any_write_rolls_back_the_whole_create()
{
  $cases = 0;
  foreach ( array( 'abde' => gr_shape( 'instrument', 'ABDE', true ), 'velmwl' => gr_shape( 'instrument', 'VELOCITY-MWL', true ),
                   'dev' => gr_shape( 'protdev', 'VELOCITY', true ), 'plain' => gr_shape( 'datadisk', 'VELOCITY', false ) ) as $label => $s )
  {
    foreach ( gr_failure_arms( $s ) as $arm )
    {
      gr_seed();
      gr_seed_history();
      $db     = gr_connect();
      $key    = uuid();
      $before = gr_state();
      gr_arm( $arm[0], $arm[1] );
      $r = gr_create( $db, 'alice', $key, $s );
      gr_disarm();
      assert_eq( 'WRITE_FAILED', $r['outcome'], "$label {$arm[0]} #{$arm[1]}: outcome" );
      assert_eq( null, $r['autoflow_id'], "$label {$arm[0]} #{$arm[1]}: no run ID" );
      assert_eq( $before, gr_state(), "$label {$arm[0]} #{$arm[1]}: every table as before" );
      $ok = gr_create( $db, 'alice', $key, $s );
      assert_eq( 'SAVED', $ok['outcome'], "$label {$arm[0]} #{$arm[1]}: the retry with the same key" );
      assert_eq( 1, gr_count( 'SELECT COUNT(*) FROM autoflow' ), "$label {$arm[0]} #{$arm[1]}: one run" );
      $cases++;
    }
  }
  assert_true( $cases >= 30, "failure points exercised: $cases" );
}

function test_gr_concurrent_identical_requests_commit_once()
{
  $root = gr_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS gr_ai_operationRecord' );
  try
  {
    for ( $round = 0; $round < 3; $round++ )
    {
      gr_seed();
      $a   = gr_connect();
      $b   = gr_connect();
      $sql = gr_sql( $a, 'save_gmp_run', 'alice', uuid(), gr_shape( 'instrument', 'ABDE', true ) );
      $a->query( $sql, MYSQLI_ASYNC );
      usleep( 100000 );
      $b->query( $sql, MYSQLI_ASYNC );
      $ra = gr_reap( $a )[0];
      $rb = gr_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( $ra['autoflow_id'], $rb['autoflow_id'], "round $round same run" );
      assert_eq( 1, gr_count( 'SELECT COUNT(*) FROM autoflow' ), "round $round one run" );
      assert_eq( 1, gr_count( 'SELECT COUNT(*) FROM autoflowGMPReportEsign' ), "round $round one review record" );
    }
  }
  finally
  {
    $root->query( "CREATE TRIGGER gr_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL gr_hook( 'operationRecord', 'I' )" );
  }
}

function test_gr_concurrent_requests_with_different_keys_each_make_a_run()
{
  gr_seed();
  gr_seed_history( 500 );
  $conns = array();
  for ( $i = 0; $i < 4; $i++ )
  {
    $c = gr_connect();
    $c->query( gr_sql( $c, 'save_gmp_run', 'alice', uuid(), gr_shape( 'instrument', 'ABDE', true, array( 'run' => gr_run_fields( 'instrument', array( 'exptype' => 'ABDE', 'runname' => "c$i" ) ) ) ) ), MYSQLI_ASYNC );
    $conns[] = $c;
  }
  $ids = array();
  foreach ( $conns as $c )
  {
    $r = gr_reap( $c )[0];
    assert_eq( 'SAVED', $r['outcome'], 'each request saves' );
    $ids[] = (int) $r['autoflow_id'];
  }
  assert_eq( 4, count( array_unique( $ids ) ), 'four distinct runs' );
  assert_true( min( $ids ) > 500, 'all above the history' );
  assert_eq( 4, gr_count( 'SELECT COUNT(*) FROM autoflowGMPReportEsign' ), 'four review records' );
}

function gr_reap( $db )
{
  $r    = $db->reap_async_query();
  $rows = $r instanceof mysqli_result ? $r->fetch_all( MYSQLI_ASSOC ) : array();
  if ( $r instanceof mysqli_result )
    $r->free();
  while ( $db->more_results() && $db->next_result() )
  {
    $x = $db->store_result();
    if ( $x instanceof mysqli_result )
      $x->free();
  }
  return $rows;
}

// ---------------------------------------------------------------------------------------------
// Reset
// ---------------------------------------------------------------------------------------------

function gr_reset_payload( $run, $over = array() )
{
  return array_merge( array( 'autoflow_id' => $run, 'intensity_id' => null, 'status_id' => null, 'failed_id' => null,
                             'analysis_ids' => array(), 'report_ids' => array(), 'expected_status' => null ), $over );
}

// A failed run with every record the reset touches. Returns the IDs the desktop would pass.
function gr_seed_failed_run( $tag, $reportIds = null )
{
  $f = gr_connect( 'fixture' );
  $f->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, expType, dataPath, filename, analysisIDs, label )
              VALUES ( 'p-$tag', 'r-$tag', 'REPORT', 'NO', 'YES', 'YES', 'VELOCITY', '/d/$tag', 'f-$tag.auc', '0', 'lbl' )" );
  $run = $f->insert_id;
  $f->query( "INSERT INTO autoflowStages ( autoflowID, liveUpdate, import, editing, reporting, esigning ) VALUES ( $run, 'STARTED', 'DONE', 'DONE', 'STARTED', 'unknown' )" );
  $f->query( "INSERT INTO autoflowIntensity ( autoflowID, intensityRI, intensityIP ) VALUES ( $run, '{}', '{}' )" );
  $intensity = $f->insert_id;
  $f->query( "INSERT INTO autoflowStatus ( autoflowID, createdGMPrun ) VALUES ( $run, '{}' )" );
  $status = $f->insert_id;
  $f->query( "INSERT INTO autoflowFailed ( autoflowID, failedStage, failedMsg ) VALUES ( $run, 'REPORT', '{}' )" );
  $failed = $f->insert_id;
  $f->query( "UPDATE autoflow SET intensityID = $intensity, statusID = $status, failedID = $failed WHERE ID = $run" );
  $analyses = array();
  foreach ( array( 1, 2 ) as $i )
  {
    $f->query( "INSERT INTO autoflowAnalysis ( tripleName, filename, aprofileGUID, invID, autoflowID, status )
                VALUES ( 't$i', 'f-$tag.auc', UUID(), 2, $run, 'COMPLETE' )" );
    $analyses[] = $f->insert_id;
    $f->query( "INSERT INTO autoflowAnalysisHistory ( requestID, tripleName, filename, aprofileGUID, invID, autoflowID )
                VALUES ( " . ( $f->insert_id + 1000 ) . ", 't$i', 'f', UUID(), 2, $run )" );
  }
  $f->query( "INSERT INTO autoflowModelsLink ( autoflowAnalysisID, modelsDesc, autoflowID ) VALUES ( {$analyses[0]}, '{}', $run )" );
  $f->query( "UPDATE autoflow SET analysisIDs = '" . implode( ',', $analyses ) . "' WHERE ID = $run" );
  $f->query( "INSERT INTO autoflowHistory ( ID, protName, runName, status, gmpRun, expType ) VALUES ( $run, 'p-$tag', 'r-$tag', 'REPORT', 'YES', 'VELOCITY' )" );
  $reports = array();
  foreach ( array( 1, 2 ) as $i )
  {
    $f->query( "INSERT INTO autoflowReport ( reportGUID, channelName, tripleDropped ) VALUES ( UUID(), 'c$i', 'dropped-$tag' )" );
    $reports[] = $f->insert_id;
    $f->query( "INSERT INTO autoflowReportRunState ( autoflowID, reportID, tripleDropped ) VALUES ( $run, {$f->insert_id}, 'dropped-$tag' )" );
  }
  $f->close();
  return array( 'run' => $run, 'intensity' => $intensity, 'status' => $status, 'failed' => $failed, 'analyses' => $analyses, 'reports' => $reports );
}

function gr_payload_for( $m, $over = array() )
{
  return gr_reset_payload( $m['run'], array_merge( array( 'intensity_id' => $m['intensity'], 'status_id' => $m['status'], 'failed_id' => $m['failed'],
                                                          'analysis_ids' => $m['analyses'], 'report_ids' => $m['reports'] ), $over ) );
}

function gr_legacy_reset( $db, $who, $m )
{
  $run = $m['run'];
  gr_call( $db, 'autoflow_stages_revert', $who, array( $run ) );
  gr_call( $db, 'delete_autoflow_intensity_record', $who, array( $run, $m['intensity'] ) );
  gr_call( $db, 'delete_autoflow_status_record', $who, array( $run, $m['status'] ) );
  gr_call( $db, 'delete_autoflow_failed_record', $who, array( $run, $m['failed'] ) );
  foreach ( $m['analyses'] as $a )
    gr_call( $db, 'update_autoflow_analysis_record_at_deletion', $who, array( 'Canceled for Failed run, top-level', $a ) );
  gr_call( $db, 'delete_autoflow_analysis_history_records_by_autoflowID', $who, array( $run ) );
  gr_call( $db, 'delete_autoflow_model_links_records_by_autoflowID', $who, array( $run ) );
  gr_call( $db, 'delete_autoflow_history_record', $who, array( $run ) );
  gr_call( $db, 'update_autoflow_at_reset_live_update', $who, array( $run ) );
  foreach ( $m['reports'] as $rid )
    gr_call( $db, 'update_autoflow_report_at_import', $who, array( $rid, 'none' ) );
}

function test_gr_reset_leaves_the_rows_the_existing_sequence_leaves()
{
  gr_seed();
  $a = gr_seed_failed_run( 'a' );
  $b = gr_seed_failed_run( 'a' );
  gr_legacy_reset( gr_connect( 'legacy' ), 'alice', $a );
  $r = gr_reset( gr_connect(), 'alice', uuid(), gr_payload_for( $b ) );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_eq( $b['run'], (int) $r['autoflow_id'] );
  assert_eq( 'LIVE_UPDATE', $r['current_status'] );
  $sa = gr_snapshot( $a['run'], $a['reports'] );
  $sb = gr_snapshot( $b['run'], $b['reports'] );
  assert_eq( 'LIVE_UPDATE', $sb['autoflow'][0]['status'], 'the run is back at LIVE_UPDATE' );
  assert_eq( array(), $sb['autoflowHistory'], 'history row gone' );
  assert_eq( array(), $sb['autoflowModelsLink'] );
  assert_eq( array(), $sb['autoflowAnalysisHistory'] );
  assert_eq( array(), $sb['autoflowIntensity'] );
  assert_eq( array(), $sb['autoflowStatus'] );
  assert_eq( array(), $sb['autoflowFailed'] );
  foreach ( $sb['autoflowAnalysis'] as $row )
    assert_eq( 'CANCELED', $row['status'], 'analysis cancelled' );
  // The reports carry the run tag in the shared flag only; both end at none
  foreach ( $b['reports'] as $rid )
    assert_eq( 1, gr_count( "SELECT COUNT(*) FROM autoflowReport WHERE reportID = $rid AND tripleDropped = 'none'" ), "report $rid reset" );
  // Same as the existing sequence, apart from the run-specific report ids
  $ra = array(); $rb = array();
  foreach ( $sa as $k => $v ) if ( strpos( $k, 'report' ) !== 0 ) $ra[ $k ] = $v;
  foreach ( $sb as $k => $v ) if ( strpos( $k, 'report' ) !== 0 ) $rb[ $k ] = $v;
  foreach ( array( 'ra', 'rb' ) as $v )
    foreach ( $$v['autoflowAnalysis'] as $i => $row )
      unset( $$v['autoflowAnalysis'][ $i ]['aprofileGUID'] );
  $ra['autoflow'][0]['protName'] = $rb['autoflow'][0]['protName'] = '';
  $ra['autoflow'][0]['runName']  = $rb['autoflow'][0]['runName']  = '';
  assert_eq( $ra, $rb, 'the same rows as the existing sequence' );
  // The run's own report state goes, which the existing sequence leaves behind
  assert_eq( 0, gr_count( "SELECT COUNT(*) FROM autoflowReportRunState WHERE autoflowID = {$b['run']}" ), 'run report state cleared' );
  assert_eq( 2, gr_count( "SELECT COUNT(*) FROM autoflowReportRunState WHERE autoflowID = {$a['run']}" ), 'the existing sequence leaves it' );
}

function test_gr_reset_retry_replays_and_conflicts()
{
  gr_seed();
  $m   = gr_seed_failed_run( 'k' );
  $db  = gr_connect();
  $key = uuid();
  $p   = gr_payload_for( $m );
  assert_eq( 'SAVED', gr_reset( $db, 'alice', $key, $p )['outcome'] );
  $before = gr_state();
  $again  = gr_reset( $db, 'alice', $key, $p );
  assert_eq( 'REPLAYED', $again['outcome'] );
  assert_eq( 'LIVE_UPDATE', $again['current_status'] );
  assert_eq( $before, gr_state(), 'the replay wrote nothing' );
  // A run that moved on is not reset again by a retry
  $f = gr_connect( 'fixture' );
  $f->query( "UPDATE autoflow SET status = 'EDITING', dataPath = '/new' WHERE ID = {$m['run']}" );
  $f->close();
  assert_eq( 'REPLAYED', gr_reset( $db, 'alice', $key, $p )['outcome'], 'retry after the run moved on' );
  assert_eq( '/new', q1( gr_connect( 'reader' ), "SELECT dataPath FROM autoflow WHERE ID = {$m['run']}" ), 'the run was left alone' );
  assert_eq( 'KEY_CONFLICT', gr_reset( $db, 'alice', $key, gr_payload_for( $m, array( 'expected_status' => 'REPORT' ) ) )['outcome'], 'other contents' );
  assert_eq( 'KEY_CONFLICT', gr_reset( $db, 'carol', $key, $p )['outcome'], 'other person' );
}

function test_gr_reset_checks_the_expected_status_and_the_run()
{
  gr_seed();
  $m  = gr_seed_failed_run( 's' );
  $db = gr_connect();
  $before = gr_state();
  $r = gr_reset( $db, 'alice', uuid(), gr_payload_for( $m, array( 'expected_status' => 'ANALYSIS' ) ) );
  assert_eq( 'STATUS_CHANGED', $r['outcome'] );
  assert_eq( 'REPORT', $r['current_status'], 'where the run is' );
  assert_eq( $before, gr_state(), 'nothing changed' );
  assert_eq( 'SAVED', gr_reset( $db, 'alice', uuid(), gr_payload_for( $m, array( 'expected_status' => 'REPORT' ) ) )['outcome'], 'the right status' );

  // A run that does not exist: nothing else is touched, unlike the separate calls
  $f = gr_connect( 'fixture' );
  $f->query( "INSERT INTO autoflowHistory ( ID, protName, runName, gmpRun, expType ) VALUES ( 9999, 'x', 'x', 'YES', 'VELOCITY' )" );
  $f->close();
  $before = gr_state();
  assert_eq( 'NOT_FOUND', gr_reset( $db, 'alice', uuid(), gr_reset_payload( 9999 ) )['outcome'], 'missing run' );
  assert_eq( $before, gr_state(), 'its history row is still there' );
  assert_eq( 'NOT_FOUND', gr_reset( $db, 'alice', uuid(), gr_reset_payload( 9999, array( 'expected_status' => 'REPORT' ) ) )['outcome'], 'missing run with a status' );
}

function test_gr_reset_skips_records_that_are_already_gone()
{
  gr_seed();
  $f = gr_connect( 'fixture' );
  $f->query( "INSERT INTO autoflow ( protName, runName, status, gmpRun, expType, dataPath ) VALUES ( 'bare', 'bare', 'ANALYSIS', 'YES', 'VELOCITY', '/x' )" );
  $run = $f->insert_id;
  $f->close();
  $r = gr_reset( gr_connect(), 'alice', uuid(), gr_reset_payload( $run, array( 'intensity_id' => 5, 'status_id' => 6, 'failed_id' => 7,
                                                                              'analysis_ids' => array( 42, 43 ), 'report_ids' => array( 77 ) ) ) );
  assert_eq( 'SAVED', $r['outcome'], 'no stages, intensity, analyses or reports to reset' );
  assert_eq( 'LIVE_UPDATE', q1( gr_connect( 'reader' ), "SELECT status FROM autoflow WHERE ID = $run" ) );
  assert_eq( null, q1( gr_connect( 'reader' ), "SELECT dataPath FROM autoflow WHERE ID = $run" ) );
}

function test_gr_reset_touches_only_the_runs_own_records()
{
  gr_seed();
  $mine  = gr_seed_failed_run( 'mine' );
  $other = gr_seed_failed_run( 'other' );
  $before = gr_snapshot( $other['run'], $other['reports'] );
  // The request names the other run's analysis, intensity, status and failed records
  $r = gr_reset( gr_connect(), 'alice', uuid(), gr_reset_payload( $mine['run'], array(
         'intensity_id' => $other['intensity'], 'status_id' => $other['status'], 'failed_id' => $other['failed'],
         'analysis_ids' => $other['analyses'] ) ) );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_eq( $before, gr_snapshot( $other['run'], $other['reports'] ), 'the other run is unchanged' );
}

function test_gr_reset_invalid_requests_change_nothing()
{
  gr_seed();
  $m  = gr_seed_failed_run( 'i' );
  $db = gr_connect();
  $p  = gr_payload_for( $m );
  $cases = array(
    'unknown member'       => array_merge( $p, array( 'extra' => 1 ) ),
    'missing member'       => array_diff_key( $p, array( 'failed_id' => 1 ) ),
    'run as text'          => array_merge( $p, array( 'autoflow_id' => 'x' ) ),
    'run zero'             => array_merge( $p, array( 'autoflow_id' => 0 ) ),
    'intensity as text'    => array_merge( $p, array( 'intensity_id' => 'x' ) ),
    'analyses not array'   => array_merge( $p, array( 'analysis_ids' => 4 ) ),
    'analyses as text'     => array_merge( $p, array( 'analysis_ids' => array( 'a' ) ) ),
    'reports as text'      => array_merge( $p, array( 'report_ids' => array( '1' ) ) ),
    'status as number'     => array_merge( $p, array( 'expected_status' => 3 ) ),
  );
  $before = gr_state();
  foreach ( $cases as $label => $c )
    assert_eq( 'INVALID_PAYLOAD', gr_reset( $db, 'alice', uuid(), $c )['outcome'], $label );
  assert_eq( 'INVALID_PAYLOAD', gr_reset( $db, 'alice', 'nope', $p )['outcome'], 'bad key' );
  assert_eq( 'INVALID_PAYLOAD', gr_reset( $db, 'alice', uuid(), '[]' )['outcome'], 'not an object' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', gr_reset( $db, 'alice', uuid(), $p, 3 )['outcome'], 'contract' );
  assert_eq( $before, gr_state(), 'state unchanged' );
}

function test_gr_a_failure_at_any_reset_write_rolls_back_the_whole_reset()
{
  $arms = array( array( 'autoflowStages', 1 ), array( 'autoflowIntensity', 1 ), array( 'autoflowStatus', 1 ), array( 'autoflowFailed', 1 ),
                 array( 'autoflowAnalysis', 1 ), array( 'autoflowAnalysis', 2 ), array( 'autoflowAnalysisHistory', 1 ), array( 'autoflowModelsLink', 1 ),
                 array( 'autoflowHistory', 1 ), array( 'autoflow', 1 ), array( 'autoflowReport', 1 ), array( 'autoflowReport', 2 ),
                 array( 'autoflowReportRunState', 1 ), array( 'operationRecord', 1 ), array( 'operationRecord', 2 ) );
  foreach ( $arms as $arm )
  {
    gr_seed();
    $m      = gr_seed_failed_run( 'f' );
    $db     = gr_connect();
    $key    = uuid();
    $p      = gr_payload_for( $m );
    $before = gr_state();
    gr_arm( $arm[0], $arm[1] );
    $r = gr_reset( $db, 'alice', $key, $p );
    gr_disarm();
    assert_eq( 'WRITE_FAILED', $r['outcome'], "{$arm[0]} #{$arm[1]}: outcome" );
    assert_eq( $before, gr_state(), "{$arm[0]} #{$arm[1]}: every table as before" );
    assert_eq( 'SAVED', gr_reset( $db, 'alice', $key, $p )['outcome'], "{$arm[0]} #{$arm[1]}: the retry with the same key" );
    assert_eq( 'LIVE_UPDATE', q1( gr_connect( 'reader' ), "SELECT status FROM autoflow WHERE ID = {$m['run']}" ), "{$arm[0]} #{$arm[1]}: reset after the retry" );
  }
}
