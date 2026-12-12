<?php
require_once __DIR__ . '/save_lib.php';
// The internal *_core routines called directly by a login with schema-wide EXECUTE, with parameter combinations no public
// entry uses. Each must refuse and leave no state change and no operation record. Run: php tests/run.php test_cd_
// Reuses the databases and seeds of the per-feature suites.

// A login like the web runtime account: table DML and EXECUTE on every routine of the suite's database
function cd_exec( $px )
{
  static $made = array();
  $name = call_user_func( "{$px}_name" );
  $user = "us3t_cd_$px";
  if ( ! isset( $made[ $px ] ) )
  {
    $made[ $px ] = true;
    $root = connect( 'root' );
    $root->query( "CREATE USER IF NOT EXISTS '$user'@'%' IDENTIFIED BY 'cd-pw'" );
    $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '$user'@'%'" );
    $root->close();
    register_shutdown_function( function () use ( $user ) {
      $root = connect( 'root' );
      $root->query( "DROP USER IF EXISTS '$user'@'%'" );
    } );
  }
  $db = new mysqli( cfg( 'host' ), $user, 'cd-pw', $name, cfg( 'port' ) );
  $db->set_charset( 'utf8mb4' );
  return $db;
}

function cd_ops( $px )
{
  $reader = call_user_func( "{$px}_connect", 'reader' );
  $reader->query( 'COMMIT' );
  $n = (int) q1( $reader, 'SELECT COUNT(*) FROM operationRecord' );
  $reader->close();
  return $n;
}

// A core's leading argument comes before the person and credential, the rest after
function cd_call( $px, $db, $core, $lead, $tail, $who = 'alice' )
{
  $p   = call_user_func( "{$px}_people" )[ $who ];
  $all = array_merge( $lead, array( $p[0], $p[1] ), $tail );
  return multi( $db, "CALL $core(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

// Calls $core as alice with the abusive leading arguments and asserts the refusal and that nothing changed
function cd_refused( $px, $db, $core, $lead, $tail, $label, $outcome = 'INVALID_PAYLOAD', $who = 'alice' )
{
  $state = call_user_func( "{$px}_state" );
  $ops   = cd_ops( $px );
  $sets  = cd_call( $px, $db, $core, $lead, $tail, $who );
  assert_eq( $outcome, $sets[0][0]['outcome'], "$label is refused" );
  assert_eq( $state, call_user_func( "{$px}_state" ), "$label changed nothing" );
  assert_eq( $ops, cd_ops( $px ), "$label wrote no operation record" );
}

// A save core: the mode is 'standalone' or 'import' as the public entries pass it, and nothing else
function cd_save_core( $px, $core, $body, $rev = null )
{
  call_user_func( "{$px}_seed" );
  $db   = cd_exec( $px );
  $tail = function () use ( $body, $rev ) { return array( 1, uuid(), $rev ? $rev() : null, tl_json( $body() ) ); };
  foreach ( array( null, '', 'bogus', 'STANDALONE', 'Import', 'standalon' ) as $mode )
    cd_refused( $px, $db, $core, array( $mode ), $tail(), "$core mode " . var_export( $mode, true ) );
  // Both modes the public entries use still work through the core
  $sets = cd_call( $px, $db, $core, array( 'standalone' ), $tail() );
  assert_eq( 'SAVED', $sets[0][0]['outcome'], "$core standalone saves" );
  $db->query( 'START TRANSACTION' );
  $sets = cd_call( $px, $db, $core, array( 'import' ), $tail() );
  $db->query( 'ROLLBACK' );
  assert_eq( 'SAVED', $sets[0][0]['outcome'], "$core import saves" );
}

function test_cd_analyte_save_core()
{
  cd_save_core( 'an', 'analyte_save_core', function () { return an_create_body( uuid() ); } );
}

function test_cd_buffer_save_core()
{
  cd_save_core( 'bs', 'buffer_save_core', function () { return bs_create_body( uuid() ); } );
}

function test_cd_project_save_core()
{
  cd_save_core( 'ps', 'project_save_core', function () { return ps_create_body( uuid() ); } );
}

function test_cd_solution_save_core()
{
  cd_save_core( 's1', 'solution_save_core', function () { return s1_create_body( uuid() ); } );
}


function test_cd_investigator_save_core()
{
  cd_save_core( 'iv', 'investigator_save_core', function () { return iv_body( 'alice', array( 'phone' => '555-0100' ) ); }, function () { return iv_rev( 'alice' ); } );
}

function test_cd_model_save_core()
{
  mw_seed();
  $db = cd_exec( 'mw' );
  foreach ( array( null, '', 'bogus', 'Model', 'NOISE', 'model ' ) as $kind )
    cd_refused( 'mw', $db, 'model_save_core', array( $kind ), array( 1, uuid(), null, tl_json( mw_model_body( 'create', uuid() ) ) ),
                'model_save_core kind ' . var_export( $kind, true ) );
  foreach ( array( 'model' => mw_model_body( 'create', uuid() ), 'noise' => mw_noise_body( 'create', uuid() ) ) as $kind => $body )
  {
    $sets = cd_call( 'mw', $db, 'model_save_core', array( $kind ), array( 1, uuid(), null, tl_json( $body ) ) );
    assert_eq( 'SAVED', $sets[0][0]['outcome'], "model_save_core $kind saves" );
  }
}

function test_cd_delete_atomic_core()
{
  da_seed();
  $db  = cd_exec( 'da' );
  $rev = da_rev( 'buffer', 1 );
  foreach ( array( null, '', 'bogus', 'Buffer', 'BUFFER', 'buffer ', 'run' ) as $kind )
    cd_refused( 'da', $db, 'delete_atomic_core', array( $kind ), array( 1, uuid(), $rev, 1 ),
                'delete_atomic_core kind ' . var_export( $kind, true ) );
  $sets = cd_call( 'da', $db, 'delete_atomic_core', array( 'buffer' ), array( 1, uuid(), $rev, 1 ) );
  assert_eq( 'DELETED', $sets[0][0]['outcome'], 'delete_atomic_core buffer deletes' );
}

function test_cd_run_protocol_delete_core()
{
  pw_seed();
  $db  = cd_exec( 'pw' );
  $rev = pw_rev( 'protocol', 1 );
  foreach ( array( null, '', 'bogus', 'Protocol', 'APROFILE', 'protocol ' ) as $kind )
    cd_refused( 'pw', $db, 'run_protocol_delete_core', array( $kind ), array( 1, uuid(), $rev, 1 ),
                'run_protocol_delete_core kind ' . var_export( $kind, true ) );
  $sets = cd_call( 'pw', $db, 'run_protocol_delete_core', array( 'protocol' ), array( 1, uuid(), $rev, 1 ) );
  assert_eq( 'DELETED', $sets[0][0]['outcome'], 'run_protocol_delete_core protocol deletes' );
}

// run_protocol_save_core has no parameter a public entry fixes, so it exposes nothing more than save_run_protocol.

function cd_dd_state()
{
  $reader = dd_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $state = array();
  foreach ( array( 'experiment', 'experimentPerson', 'rawData', 'editedData', 'model', 'modelPerson', 'noise', 'report',
                   'experimentRunReservation', 'access_audit', 'operationRecord' ) as $t )
    $state[ $t ] = q( $reader, "SELECT * FROM `$t` ORDER BY 1" );
  $reader->close();
  return $state;
}

function cd_expdel( $db, $level, $id, $enforce, $expected, $caller, $who = 'alice' )
{
  $p = dd_people()[ $who ];
  multi( $db, 'CALL expdel_core(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                           array( $p[0], $p[1], $level, $id, $enforce, $expected, $caller ) ) ) . ')' );
  return (int) q1( $db, 'SELECT @US3_LAST_ERRNO' );
}

function test_cd_expdel_core()
{
  dd_seed();
  $db = cd_exec( 'dd' );
  // The pairs the public entries use are the only ones accepted
  $abuse = array(
    'GMP guard skipped on a raw record'      => array( 'raw', 121, 0, null, 'delete_rawData_record' ),
    'GMP guard skipped, other label'         => array( 'raw', 121, 0, null, 'delete_rawData' ),
    'enforce 2 is not 1'                     => array( 'raw', 121, 2, null, 'delete_rawData_record' ),
    'enforce NULL'                           => array( 'raw', 121, null, null, 'delete_rawData_record' ),
    'edit with the checked label, no guard'  => array( 'edit', 221, 0, null, 'delete_editedData_checked' ),
    'edit guarded with the legacy label'     => array( 'edit', 201, 1, null, 'delete_editedData' ),
    'experiment guarded'                     => array( 'experiment', 10, 1, null, 'delete_experiment' ),
    'rawset guarded'                         => array( 'rawset', 10, 1, null, 'delete_rawData' ),
    'forged audit label'                     => array( 'experiment', 10, 0, null, 'forged' ),
    'label of another entry'                 => array( 'experiment', 10, 0, null, 'delete_rawData' ),
    'empty label'                            => array( 'experiment', 10, 0, null, '' ),
    'NULL label'                             => array( 'experiment', 10, 0, null, null ),
    'revision on an unchecked delete'        => array( 'experiment', 10, 0, 1, 'delete_experiment' ),
    'unknown level'                          => array( 'bogus', 10, 0, null, 'delete_experiment' ),
    'NULL level'                             => array( null, 10, 0, null, 'delete_experiment' ),
    'level in other case'                    => array( 'EXPERIMENT', 10, 0, null, 'delete_experiment' ),
    'label in other case'                    => array( 'experiment', 10, 0, null, 'DELETE_EXPERIMENT' ),
  );
  foreach ( $abuse as $label => $a )
  {
    $before = cd_dd_state();
    assert_eq( 201, cd_expdel( $db, $a[0], $a[1], $a[2], $a[3], $a[4] ), "$label is refused as not permitted" );
    assert_eq( $before, cd_dd_state(), "$label changed nothing and wrote no audit row" );
  }
  // The legitimate pairs still run
  assert_eq( 0, cd_expdel( $db, 'edit', 201, 0, null, 'delete_editedData' ), 'legacy edit delete' );
  assert_eq( 0, cd_expdel( $db, 'experiment', 10, 0, null, 'delete_experiment' ), 'legacy experiment delete' );
  assert_eq( 1, (int) q1( dd_connect( 'reader' ), "SELECT COUNT(*) FROM access_audit WHERE action = 'EXPERIMENT_DATA_DELETE'" ), 'one audit row' );
}
