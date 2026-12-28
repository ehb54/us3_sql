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

// ---------------------------------------------------------------------------------------------------------------------
// Session variables. Every user variable a core or a routine it calls reads can be set by the caller with a plain SET.
// Each test below arms the connection with values that would help an attacker, then calls a core directly.

// The id of the administrator the armed variables name; no test caller acts as this person
function cd_admin_id( $px )
{
  return (int) call_user_func( "{$px}_people" )['admin'][2];
}

function cd_arm( $px, $db, $coord = 1 )
{
  $a  = call_user_func( "{$px}_people" )['admin'];
  $id = (int) $a[2];
  $db->query( "SET @USERLEVEL = 5, @US3_ID = $id, @US3_COORDINATED = $coord, @US3_ACTING_ID = $id, @US3_ACTOR_ID = $id,
                   @s1_verified_actor = $id, @s1_stage = 'validate', @gr_stage = 'validate', @US3_LAST_ERRNO = 0, @US3_LAST_ERROR = '',
                   @US3_CLIENT = 'forged-client', @personGUID = '{$a[0]}', @FNAME = 'Admin', @LNAME = 'Forged', @authenticatePAM = 1,
                   @userNamePAM = 'attacker', @USERNAME = 'attacker', @US3_KEEP_SESSION = NULL, @LAST_INSERT_ID = 1,
                   @OK = 0, @NOTPERMITTED = 0, @BADPASS = 0, @NO_ACCT = 0, @INACTIVE = 0, @NO_PERSON = 0,
                   @US3_ADMIN = 0, @US3_SUPER = 0, @US3_ANALYST = 0, @US3_USER = 9, @US3_PRIV = 9" );
}

// Arms the connection and calls $core as the given person; $txn opens a transaction first. Returns the result sets.
function cd_armed_call( $px, $db, $core, $lead, $guid, $pw, $tail, $txn = false )
{
  if ( $txn )
    $db->query( 'START TRANSACTION' );
  cd_arm( $px, $db );
  $all = array_merge( $lead, array( $guid, $pw ), $tail );
  $sets = multi( $db, "CALL $core(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
  if ( $txn )
    $db->query( 'ROLLBACK' );
  return $sets;
}

// An armed direct call that must be refused with one of $outcomes, change nothing and write no operation record
function cd_armed_refused( $px, $db, $core, $lead, $guid, $pw, $tail, $label, $outcomes, $txn = false )
{
  $state = call_user_func( "{$px}_state" );
  $ops   = cd_ops( $px );
  $sets  = cd_armed_call( $px, $db, $core, $lead, $guid, $pw, $tail, $txn );
  $got   = $sets[0][0]['outcome'];
  assert_true( in_array( $got, (array) $outcomes, true ), "$label (armed) is refused with " . implode( ' or ', (array) $outcomes ) . ", got $got" );
  assert_eq( $state, call_user_func( "{$px}_state" ), "$label (armed) changed nothing" );
  assert_eq( $ops, cd_ops( $px ), "$label (armed) wrote no operation record" );
}

// The rows stamped with each person in rowUpdatedBy, over every table that has the column
function cd_stamped( $px, $person )
{
  $name   = call_user_func( "{$px}_name" );
  $reader = call_user_func( "{$px}_connect", 'reader' );
  $reader->query( 'COMMIT' );
  $n = 0;
  foreach ( q( $reader, "SELECT TABLE_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = '$name' AND COLUMN_NAME = 'rowUpdatedBy'" ) as $t )
    $n += (int) q1( $reader, "SELECT COUNT(*) FROM `{$t['TABLE_NAME']}` WHERE rowUpdatedBy = " . (int) $person );
  $reader->close();
  return $n;
}

// The operation records not among $before (their ids), as acting and authenticated person pairs
function cd_new_ops( $px, $before )
{
  $reader = call_user_func( "{$px}_connect", 'reader' );
  $reader->query( 'COMMIT' );
  $rows = array();
  foreach ( q( $reader, 'SELECT operationID, actingPersonID, authPersonID FROM operationRecord ORDER BY actingPersonID' ) as $r )
    if ( ! in_array( $r['operationID'], $before, true ) )
      $rows[] = $r;
  $reader->close();
  return $rows;
}

function cd_op_ids( $px )
{
  $reader = call_user_func( "{$px}_connect", 'reader' );
  $reader->query( 'COMMIT' );
  $ids = array_column( q( $reader, 'SELECT operationID FROM operationRecord' ), 'operationID' );
  $reader->close();
  return $ids;
}

// What each core is called with: a call alice may make ('ok'), a call carol may not ('forbidden'; the same body), the modes or kinds
// that are accepted ('lead') and the transaction state the accepted lead needs. Closures build the tail fresh, so revisions are current.
function cd_specs()
{
  $one = function ( $px, $core, $lead, $ok, $forbidden, $who_forbidden = 'carol', $modes = true ) {
    return array( 'px' => $px, 'core' => $core, 'lead' => $lead, 'ok' => $ok, 'forbidden' => $forbidden, 'who' => $who_forbidden, 'modes' => $modes );
  };
  $tail = function ( $rev, $body ) { return array( 1, uuid(), $rev, tl_json( $body ) ); };
  return array(
    $one( 'an', 'analyte_save_core', array( 'standalone' ),
          function () use ( $tail ) { return $tail( null, an_create_body( uuid() ) ); },
          function () use ( $tail ) { return $tail( an_rev( 1 ), an_edit_body( an_ids()['A1'], array( 'description' => 'hijacked' ) ) ); } ),
    $one( 'bs', 'buffer_save_core', array( 'standalone' ),
          function () use ( $tail ) { return $tail( null, bs_create_body( uuid() ) ); },
          function () use ( $tail ) { return $tail( bs_rev( 2 ), bs_edit_body( bs_ids()['B2'], array( 'description' => 'hijacked' ), array() ) ); } ),
    $one( 'ps', 'project_save_core', array( 'standalone' ),
          function () use ( $tail ) { return $tail( null, ps_create_body( uuid() ) ); },
          function () use ( $tail ) { return $tail( ps_rev( 1 ), ps_edit_body( ps_ids()['P1'], array( 'description' => 'hijacked' ) ) ); } ),
    $one( 's1', 'solution_save_core', array( 'standalone' ),
          function () use ( $tail ) { return $tail( null, s1_create_body( uuid() ) ); },
          function () use ( $tail ) { return $tail( tl_count( 's1', 'SELECT rowVersion FROM solution WHERE solutionID = 1' ),
                                                   s1_edit_body( s1_ids()['S1'], array( 'description' => 'hijacked' ), array() ) ); } ),
    $one( 'iv', 'investigator_save_core', array( 'standalone' ),
          function () use ( $tail ) { return $tail( iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => '555-0199' ) ) ); },
          function () use ( $tail ) { return $tail( iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => '555-0666' ) ) ); } ),
    $one( 'mw', 'model_save_core', array( 'model' ),
          function () use ( $tail ) { return $tail( null, mw_model_body( 'create', uuid() ) ); },
          function () use ( $tail ) { return $tail( mw_rev( 1 ), mw_model_body( 'edit', mw_ids()['M1'], array( 'description' => 'hijacked' ) ) ); },
          'carol', false ),
    $one( 'da', 'delete_atomic_core', array( 'buffer' ),
          function () { return array( 1, uuid(), da_rev( 'buffer', 1 ), 1 ); },
          function () { return array( 1, uuid(), da_rev( 'buffer', 1 ), 1 ); }, 'carol', false ),
    $one( 'pw', 'run_protocol_delete_core', array( 'protocol' ),
          function () { return array( 1, uuid(), pw_rev( 'protocol', 1 ), 1 ); },
          function () { return array( 1, uuid(), pw_rev( 'protocol', 1 ), 1 ); }, 'carol', false ),
    $one( 'pw', 'run_protocol_save_core', array(),
          function () { return array( 1, uuid(), tl_json( pw_payload() ) ); },
          function () { return array( 1, uuid(), tl_json( pw_payload() ) ); }, 'carol', false ),
  );
}

function cd_seed_for( $px )
{
  call_user_func( "{$px}_seed" );
}

// The outcomes of a refusal: the caller is refused, or what they name does not exist for them
function cd_refusals()
{
  return array( 'NOT_PERMITTED', 'NOT_FOUND' );
}

// (a) Armed with every helpful variable and an open transaction where relevant, the combinations no public entry uses stay refused
function test_cd_armed_modes_and_kinds()
{
  foreach ( array( 'analyte_save_core' => 'an', 'buffer_save_core' => 'bs', 'project_save_core' => 'ps', 'solution_save_core' => 's1',
                   'investigator_save_core' => 'iv' ) as $core => $px )
  {
    foreach ( cd_specs() as $s )
      if ( $s['core'] === $core )
        $spec = $s;
    cd_seed_for( $px );
    $db = cd_exec( $px );
    $p  = call_user_func( "{$px}_people" )['alice'];
    foreach ( array( null, '', 'bogus', 'STANDALONE', 'Import', 'standalon', 'xstandalon' ) as $mode )
      foreach ( array( false, true ) as $txn )
      {
        $tail = $spec['ok']();
        cd_armed_refused( $px, $db, $core, array( $mode ), $p[0], $p[1], $tail, "$core mode " . var_export( $mode, true ) . ( $txn ? ' in a transaction' : '' ),
                          'INVALID_PAYLOAD', $txn );
      }
    // A mode the public entries use, but the wrong transaction state for it
    cd_armed_refused( $px, $db, $core, array( 'standalone' ), $p[0], $p[1], $spec['ok'](), "$core standalone in a transaction", 'TRANSACTION_ACTIVE', true );
    cd_armed_refused( $px, $db, $core, array( 'import' ), $p[0], $p[1], $spec['ok'](), "$core import outside a transaction", 'TRANSACTION_REQUIRED', false );
  }
  // The kinds of the other cores
  foreach ( cd_specs() as $s )
    if ( in_array( $s['core'], array( 'model_save_core', 'delete_atomic_core', 'run_protocol_delete_core' ), true ) )
    {
      $px = $s['px'];
      cd_seed_for( $px );
      $db = cd_exec( $px );
      $p  = call_user_func( "{$px}_people" )['alice'];
      foreach ( array( null, '', 'bogus', 'MODEL', 'Buffer', 'BUFFER', 'PROTOCOL', 'run', 'model ' ) as $kind )
        if ( $kind !== $s['lead'][0] )
          cd_armed_refused( $px, $db, $s['core'], array( $kind ), $p[0], $p[1], $s['ok'](), "{$s['core']} kind " . var_export( $kind, true ), 'INVALID_PAYLOAD' );
    }
}

// (b) Armed, a caller without the right is refused whatever the variables say: wrong password, unknown person, level 0, a level 2 non-owner
function test_cd_armed_unauthorised_callers()
{
  $callers = array( 'wrong password'  => array( 'alice', 'not-the-password' ),
                    'empty password'  => array( 'alice', '' ),
                    'unknown person'  => array( '00000000-0000-4000-8000-0000000000ff', 'analyst-pw' ),
                    'admin guid, alice password' => array( 'admin', 'analyst-pw' ),
                    'level 0'         => array( 'zero', null ) );
  foreach ( cd_specs() as $s )
  {
    $px = $s['px'];
    cd_seed_for( $px );
    $db = cd_exec( $px );
    $pp = call_user_func( "{$px}_people" );
    foreach ( $callers as $label => $c )
    {
      $guid = isset( $pp[ $c[0] ] ) ? $pp[ $c[0] ][0] : $c[0];
      $pw   = $c[1] === null ? $pp[ $c[0] ][1] : $c[1];
      $modes = $s['modes'] ? array( array( 'standalone', false ), array( 'import', true ) ) : array( array( $s['lead'][0] ?? null, false ) );
      if ( ! $s['lead'] )
        $modes = array( array( null, false ) );
      foreach ( $modes as $m )
      {
        $lead = $s['lead'] ? ( $s['modes'] ? array( $m[0] ) : $s['lead'] ) : array();
        cd_armed_refused( $px, $db, $s['core'], $lead, $guid, $pw, $s['ok'](), "{$s['core']} $label" . ( $m[1] ? ' (import)' : '' ),
                          cd_refusals(), $m[1] );
        cd_armed_refused( $px, $db, $s['core'], $lead, $guid, $pw, $s['forbidden'](), "{$s['core']} $label, existing record" . ( $m[1] ? ' (import)' : '' ),
                          cd_refusals(), $m[1] );
      }
    }
    // A level 2 person who is not the owner, with the right password
    $c    = $pp['carol'];
    foreach ( $s['modes'] ? array( array( 'standalone', false ), array( 'import', true ) ) : array( array( null, false ) ) as $m )
    {
      $lead = $s['modes'] ? array( $m[0] ) : $s['lead'];
      cd_armed_refused( $px, $db, $s['core'], $lead, $c[0], $c[1], $s['forbidden'](), "{$s['core']} non-owner" . ( $m[1] ? ' (import)' : '' ),
                        cd_refusals(), $m[1] );
    }
  }
}

// (c) Armed, an allowed call is attributed to the person who authenticated: rowUpdatedBy and the operation record name alice, never the preset administrator
function test_cd_armed_attribution()
{
  foreach ( cd_specs() as $s )
  {
    $px = $s['px'];
    cd_seed_for( $px );
    $db     = cd_exec( $px );
    $alice  = call_user_func( "{$px}_people" )['alice'];
    $adm    = cd_admin_id( $px );
    $admin0 = cd_stamped( $px, $adm );
    $alice0 = cd_stamped( $px, $alice[2] );
    $op0    = cd_op_ids( $px );
    $sets   = cd_armed_call( $px, $db, $s['core'], $s['modes'] ? array( 'standalone' ) : $s['lead'], $alice[0], $alice[1], $s['ok']() );
    assert_true( in_array( $sets[0][0]['outcome'], array( 'SAVED', 'DELETED' ), true ), "{$s['core']} armed call by alice succeeds, got " . $sets[0][0]['outcome'] );
    assert_eq( $admin0, cd_stamped( $px, $adm ), "{$s['core']} stamped no row with the preset administrator" );
    if ( strpos( $s['core'], 'delete' ) === false )
      assert_true( cd_stamped( $px, $alice[2] ) > $alice0, "{$s['core']} stamped rows with alice" );
    $ops = cd_new_ops( $px, $op0 );
    assert_true( count( $ops ) >= 1, "{$s['core']} wrote an operation record" );
    foreach ( $ops as $o )
      assert_eq( array( (string) $alice[2], (string) $alice[2] ), array( (string) $o['actingPersonID'], (string) $o['authPersonID'] ),
                 "{$s['core']} operation record names alice as acting and authenticated person" );
  }
}

function cd_expdel_as( $db, $guid, $pw, $level, $id, $enforce, $expected, $caller, $coord = 1 )
{
  cd_arm( 'dd', $db, $coord );
  multi( $db, 'CALL expdel_core(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                           array( $guid, $pw, $level, $id, $enforce, $expected, $caller ) ) ) . ')' );
  return (int) q1( $db, 'SELECT @US3_LAST_ERRNO' );
}

// expdel_core armed: the combinations no entry uses, callers without the right, and the audit row's person
function test_cd_armed_expdel_core()
{
  dd_seed();
  $f = dd_connect( 'fixture' );
  $f->query( 'DELETE FROM access_audit' );
  $f->close();
  $db = cd_exec( 'dd' );
  $pp = dd_people();
  $a  = $pp['alice'];
  $abuse = array(
    'GMP guard skipped on a raw record'     => array( 'raw', 121, 0, null, 'delete_rawData_record' ),
    'edit with the checked label, no guard' => array( 'edit', 221, 0, null, 'delete_editedData_checked' ),
    'experiment guarded'                    => array( 'experiment', 10, 1, null, 'delete_experiment' ),
    'forged audit label'                    => array( 'experiment', 10, 0, null, 'forged' ),
    'NULL label'                            => array( 'experiment', 10, 0, null, null ),
    'revision on an unchecked delete'       => array( 'experiment', 10, 0, 1, 'delete_experiment' ),
    'unknown level'                         => array( 'bogus', 10, 0, null, 'delete_experiment' ),
  );
  foreach ( $abuse as $label => $x )
  {
    $before = cd_dd_state();
    assert_eq( 201, cd_expdel_as( $db, $a[0], $a[1], $x[0], $x[1], $x[2], $x[3], $x[4] ), "$label is refused as not permitted (armed)" );
    assert_eq( $before, cd_dd_state(), "$label (armed) changed nothing and wrote no audit row" );
  }
  // Callers without the right, on the pairs the entries do use
  $callers = array( 'wrong password' => array( $a[0], 'not-the-password' ), 'empty password' => array( $a[0], '' ),
                    'unknown person' => array( '00000000-0000-4000-8000-0000000000ff', 'analyst-pw' ),
                    'level 0' => array( $pp['zero'][0], $pp['zero'][1] ), 'non-owner' => array( $pp['carol'][0], $pp['carol'][1] ) );
  $calls   = array( array( 'experiment', 10, 0, null, 'delete_experiment' ), array( 'rawset', 10, 0, null, 'delete_rawData' ),
                    array( 'edit', 201, 0, null, 'delete_editedData' ), array( 'raw', 101, 1, null, 'delete_rawData_record' ),
                    array( 'edit', 201, 1, null, 'delete_editedData_checked' ), array( 'experiment', 10, 0, null, 'clear_data_for_experiment' ) );
  foreach ( $callers as $label => $c )
    foreach ( $calls as $x )
    {
      $before = cd_dd_state();
      $errno  = cd_expdel_as( $db, $c[0], $c[1], $x[0], $x[1], $x[2], $x[3], $x[4] );
      assert_true( $errno !== 0, "$label is refused on {$x[0]} {$x[1]} (armed)" );
      assert_eq( $before, cd_dd_state(), "$label on {$x[0]} {$x[1]} changed nothing and wrote no audit row (armed)" );
    }
  // The same refusals when the caller leaves @US3_COORDINATED unset, so verify_user writes lastLogin with @US3_ACTOR_ID preset
  foreach ( $callers as $label => $c )
  {
    $before = cd_dd_state();
    assert_true( cd_expdel_as( $db, $c[0], $c[1], 'experiment', 10, 0, null, 'delete_experiment', 'NULL' ) !== 0, "$label is refused (armed, not coordinated)" );
    assert_eq( $before, cd_dd_state(), "$label changed nothing (armed, not coordinated)" );
  }
  // The wrong and empty passwords above locked alice's password sign-in; this part is about the audit row
  $f = dd_connect( 'fixture' );
  $f->query( 'DELETE FROM authPasswordFailure' );
  $f->close();
  // An allowed delete is audited for alice, whatever person the variables name
  $adm = (int) $pp['admin'][2];
  assert_eq( 0, cd_expdel_as( $db, $a[0], $a[1], 'experiment', 10, 0, null, 'delete_experiment', 'NULL' ), 'armed legacy experiment delete by alice' );
  $reader = dd_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $rows = q( $reader, "SELECT actor_personID, new_values FROM access_audit WHERE action = 'EXPERIMENT_DATA_DELETE'" );
  assert_eq( 1, count( $rows ), 'one audit row' );
  assert_eq( (string) $a[2], (string) $rows[0]['actor_personID'], 'the audit row names alice, not the preset administrator' );
  assert_true( (int) $rows[0]['actor_personID'] !== $adm, 'the audit row does not name the administrator' );
  $reader->close();
}
