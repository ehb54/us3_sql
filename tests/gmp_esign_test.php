<?php
// GMP e-signature record: authority on the existing procedures, sign_gmp_review_record,
// archive_gmp_review_record, gmp_review_capabilities and get_gmp_review_revision.
// Run with: php tests/run.php ge_
//
// Two databases are loaded: the one under test and an oracle loaded from the SQL this change started from
// (US3_TEST_ESIGN_ORACLE_COMMIT, default 491c790; the test is skipped when git cannot supply it). The same
// calls run against both, so the permission matrix shows what the old procedures allowed and what is now refused.

function ge_name()
{
  return cfg( 'db' ) . '_ge';
}

function ge_oracle_name()
{
  return cfg( 'db' ) . '_geold';
}

function ge_logins()
{
  return array( 'app'     => array( 'us3t_ge_app',     'ge-app-pw' ),
                'reader'  => array( 'us3t_ge_reader',  'ge-reader-pw' ),
                'fixture' => array( 'us3t_ge_fixture', 'ge-fixture-pw' ) );
}

function ge_allowlist()
{
  return array( 'validate_user', 'get_user_info', 'gmp_review_capabilities', 'sign_gmp_review_record',
                'archive_gmp_review_record', 'get_gmp_review_revision' );
}

function ge_connect( $who = 'fixture', $name = null )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name ?: ge_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = ge_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, $name ?: ge_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, level
function ge_people()
{
  return array(
    'owner'  => array( '00000000-0000-4000-8000-000000000002', 'owner-pw', 2, 2 ),
    'first'  => array( '00000000-0000-4000-8000-000000000003', 'first-pw', 3, 2 ),
    'second' => array( '00000000-0000-4000-8000-000000000005', 'second-pw', 5, 2 ),
    'other'  => array( '00000000-0000-4000-8000-000000000006', 'other-pw', 6, 2 ),
    'admin'  => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
  );
}

function ge_insert_people( $root )
{
  foreach ( ge_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
}

// The SQL the change started from, exported to a directory; null when git cannot supply it
function ge_oracle_dir()
{
  static $dir = false;
  if ( $dir !== false )
    return $dir;
  $commit = env( 'US3_TEST_ESIGN_ORACLE_COMMIT', '491c790' );
  $tmp    = sys_get_temp_dir() . '/us3_ge_oracle_' . getmypid();
  mkdir( $tmp );
  exec( 'cd ' . escapeshellarg( dirname( __DIR__ ) ) . ' && git archive ' . escapeshellarg( $commit ) . ' | tar -x -C ' . escapeshellarg( $tmp ) . ' 2>&1', $out, $rc );
  $dir = ( $rc === 0 && file_exists( "$tmp/us3_autoflow_procs.sql" ) ) ? $tmp : null;
  return $dir;
}

function ge_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $root = connect( 'root' );
  foreach ( ge_logins() as $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->close();

  $dbs = array( ge_name() => null );
  if ( ge_oracle_dir() !== null )
    $dbs[ ge_oracle_name() ] = ge_oracle_dir();
  foreach ( $dbs as $name => $dir )
  {
    load_instance( $name, null, $dir );
    mysql_cli( $name, __DIR__ . '/fixtures/esign_hooks.sql' );
    $root = connect( 'root' );
    $root->select_db( $name );
    ge_insert_people( $root );
    $root->query( "GRANT SELECT ON `$name`.* TO '" . ge_logins()['reader'][0] . "'@'%'" );
    $root->query( "GRANT ALL ON `$name`.* TO '" . ge_logins()['fixture'][0] . "'@'%'" );
    if ( $dir === null )
      foreach ( ge_allowlist() as $routine )
        $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . ge_logins()['app'][0] . "'@'%'" );
    $root->close();
  }

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . ge_name() . '`' );
    $root->query( 'DROP DATABASE IF EXISTS `' . ge_oracle_name() . '`' );
    foreach ( ge_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
    $dir = ge_oracle_dir();
    if ( $dir )
      exec( 'rm -rf ' . escapeshellarg( $dir ) );
  } );
}

function ge_json( $v )
{
  return json_encode( $v, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE );
}

function ge_names()
{
  return array( 2 => '2. Test, owner', 3 => '3. Test, first', 5 => '5. Test, second', 6 => '6. Test, other' );
}

function ge_signed_entry( $id )
{
  return array( ge_names()[ $id ] => array( 'Comment' => 'ok', 'Decision' => 'Approve', 'timeDate' => '01-01-2026 00:00:00 (UTC)' ) );
}

// Resets one database to the seed. Run 100 (owner 2) has record 11 with first (3) then second (5) to sign.
// Run 101 (owner 2) has record 12 fully signed by 3 and 5. Run 102 (owner 6) has record 13 with first to sign.
function ge_seed( $name = null )
{
  ge_boot();
  $name = $name ?: ge_name();
  $f    = ge_connect( 'fixture', $name );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'autoflowGMPReportEsign', 'autoflowGMPReportEsignHistory', 'autoflow', 'autoflowHistory',
                   'operationRecord', 'ge_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  $n = ge_names();
  foreach ( array( 100 => 2, 101 => 2, 102 => 6 ) as $id => $inv )
    $f->query( "INSERT INTO autoflow ( ID, runName, invID ) VALUES ( $id, 'run$id', $inv )" );
  $open  = ge_json( array( 'to_sign' => array( $n[3], $n[5] ), 'signed' => array() ) );
  $done  = ge_json( array( 'to_sign' => array(), 'signed' => array( ge_signed_entry( 3 ), ge_signed_entry( 5 ) ) ) );
  $first = ge_json( array( 'to_sign' => array( $n[3] ), 'signed' => array() ) );
  $f->query( "INSERT INTO autoflowGMPReportEsign ( ID, autoflowID, autoflowName, operatorListJson, reviewersListJson,
                                                   approversListJson, eSignStatusJson, eSignStatusAll )
              VALUES ( 11, 100, 'run100', '[]', '[\"3. Test, first\"]', '[]', '" . $f->real_escape_string( $open ) . "', 'NO' ),
                     ( 12, 101, 'run101', '[]', '[\"3. Test, first\"]', '[]', '" . $f->real_escape_string( $done ) . "', 'YES' ),
                     ( 13, 102, 'run102', '[]', '[\"3. Test, first\"]', '[]', '" . $f->real_escape_string( $first ) . "', 'NO' )" );
  $f->close();
}

function ge_call( $db, $proc, $who, $args = array() )
{
  $p   = ge_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function ge_rev( $id = 11 )
{
  $r = ge_connect( 'reader' );
  $v = q1( $r, "SELECT rowVersion FROM autoflowGMPReportEsign WHERE ID = $id" );
  $r->close();
  return $v === null ? null : (int) $v;
}

function ge_one( $sql, $name = null )
{
  $r = ge_connect( 'reader', $name );
  $v = q1( $r, $sql );
  $r->close();
  return $v;
}

function ge_rows( $sql, $name = null )
{
  $r = ge_connect( 'reader', $name );
  $v = q( $r, $sql );
  $r->close();
  return $v;
}

function ge_state( $name = null )
{
  $r = ge_connect( 'reader', $name );
  $s = array(
    'live'    => q( $r, 'SELECT * FROM autoflowGMPReportEsign ORDER BY ID' ),
    'history' => q( $r, 'SELECT * FROM autoflowGMPReportEsignHistory ORDER BY ID' ),
    'ops'     => q( $r, 'SELECT operationID, kind, receipt FROM operationRecord ORDER BY operationID' ) );
  $r->close();
  return $s;
}

function ge_sign( $db, $who, $key, $revision, $over = array(), $id = 11, $af = 100 )
{
  $payload = array_merge( array( 'esign_id' => $id, 'autoflow_id' => $af, 'comment' => 'looks right',
                                 'decision' => 'Approve', 'time_date' => '12-11-2026 10:00:00 (UTC)' ), $over );
  $sets = ge_call( $db, 'sign_gmp_review_record', $who, array( 1, $key, $revision, ge_json( $payload ) ) );
  assert_eq( 1, count( $sets ), 'sign returns one result set' );
  assert_eq( 1, count( $sets[0] ), 'sign returns one row' );
  return $sets[0][0];
}

function ge_archive( $db, $who, $key, $revision, $id = 12, $af = 101 )
{
  $sets = ge_call( $db, 'archive_gmp_review_record', $who, array( 1, $key, $revision, ge_json( array( 'esign_id' => $id, 'autoflow_id' => $af ) ) ) );
  assert_eq( 1, count( $sets ), 'archive returns one result set' );
  assert_eq( 1, count( $sets[0] ), 'archive returns one row' );
  return $sets[0][0];
}

// ---------------------------------------------------------------------------------------------
// Authority of the existing procedures: the same calls against the old SQL and the new SQL
// ---------------------------------------------------------------------------------------------

// One legacy call as a person; the procedure's status, or the SQL error number when it raises one
function ge_legacy( $db, $op, $who, $id, $af )
{
  $args = array(
    'esigner' => array( 'update_gmp_review_record_by_esigner', array( $id, $af, ge_json( array( 'to_sign' => array(), 'signed' => array() ) ), 'YES' ) ),
    'admin'   => array( 'update_gmp_review_record_by_admin', array( $id, $af, '[]', '[]', '[]', '[]', ge_json( array( 'to_sign' => array( ge_names()[3] ), 'signed' => array() ) ), '[]' ) ),
    'history' => array( 'new_gmp_review_history_record', array( $id ) ),
    'delete'  => array( 'delete_gmp_review_record_by_id', array( $id ) ),
  )[ $op ];
  try
  {
    $sets = ge_call( $db, $args[0], $who, $args[1] );
    return (int) $sets[0][0]['status'];
  }
  catch ( mysqli_sql_exception $e )
  {
    return -$e->getCode();
  }
}

// [operation, record, run, who] => allowed by the new SQL. The old SQL allowed every signed-in caller.
function ge_matrix()
{
  $m = array();
  $who = array( 'owner', 'first', 'second', 'other', 'admin' );
  // Record 11, run 100 (owner 2), first (3) is at the head of to_sign, not fully signed
  $allowed = array(
    'esigner' => array( 'owner', 'first', 'admin' ),
    'admin'   => array( 'owner', 'admin' ),
    'history' => array( 'owner', 'admin' ),
    'delete'  => array( 'owner', 'admin' ) );
  foreach ( $allowed as $op => $ok )
    foreach ( $who as $w )
      $m[] = array( $op, 11, 100, $w, in_array( $w, $ok ) );
  // Record 12, run 101 (owner 2), fully signed by first (3) and second (5)
  foreach ( array( 'history', 'delete' ) as $op )
    foreach ( $who as $w )
      $m[] = array( $op, 12, 101, $w, in_array( $w, array( 'owner', 'first', 'second', 'admin' ) ) );
  // Record 13, run 102 (owner 6): the run owner is not the head signer
  foreach ( array( 'esigner', 'admin' ) as $op )
    foreach ( $who as $w )
      $m[] = array( $op, 13, 102, $w, $op === 'esigner' ? in_array( $w, array( 'other', 'first', 'admin' ) ) : in_array( $w, array( 'other', 'admin' ) ) );
  return $m;
}

function test_ge_permission_matrix_against_the_old_procedures()
{
  ge_seed();
  if ( ge_oracle_dir() === null )
  {
    echo "     (skipped: the oracle SQL could not be exported with git)\n";
    return;
  }
  ge_seed( ge_oracle_name() );
  $ok     = config_code( 'OK' );
  $denied = config_code( 'NOTPERMITTED' );
  $cases  = 0;
  $newly  = array();
  foreach ( ge_matrix() as $c )
  {
    list( $op, $id, $af, $who, $allowed ) = $c;
    $cases++;
    foreach ( array( 'old' => ge_oracle_name(), 'new' => ge_name() ) as $which => $name )
    {
      ge_seed( $name );
      $db = ge_connect( 'fixture', $name );
      $st = ge_legacy( $db, $op, $who, $id, $af );
      $db->close();
      if ( $which === 'old' )
        assert_eq( $ok, $st, "old $op on record $id as $who is allowed to every signed-in caller" );
      else
      {
        assert_eq( $allowed ? $ok : $denied, $st, "new $op on record $id as $who" );
        if ( ! $allowed )
          $newly[] = "$op:$id:$who";
      }
    }
  }
  echo "     ($cases legacy cases; newly refused: " . count( $newly ) . ")\n";
  assert_true( count( $newly ) > 0, 'some callers are newly refused' );
}

function test_ge_refused_legacy_calls_change_nothing()
{
  ge_seed();
  $db     = ge_connect();
  $before = ge_state();
  foreach ( array( array( 'esigner', 'other', 11, 100 ), array( 'admin', 'first', 11, 100 ), array( 'history', 'other', 12, 101 ),
                   array( 'delete', 'other', 12, 101 ), array( 'history', 'second', 11, 100 ), array( 'delete', 'first', 11, 100 ) ) as $c )
    assert_eq( config_code( 'NOTPERMITTED' ), ge_legacy( $db, $c[0], $c[1], $c[2], $c[3] ), "{$c[0]} as {$c[1]}" );
  assert_eq( $before, ge_state(), 'a refused call writes nothing' );
}

function test_ge_legacy_missing_record_and_bad_credentials_keep_their_answers()
{
  ge_seed();
  $db = ge_connect();
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), ge_legacy( $db, 'delete', 'other', 999, 100 ), 'delete of a missing record' );
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), ge_legacy( $db, 'history', 'other', 999, 100 ), 'history of a missing record' );
  assert_eq( config_code( 'NO_AUTOFLOW_RECORD' ), ge_legacy( $db, 'esigner', 'other', 999, 100 ), 'update of a missing record' );
  $sets = multi( $db, "CALL delete_gmp_review_record_by_id( '" . ge_people()['owner'][0] . "', 'wrong', 12 )" );
  assert_true( (int) $sets[0][0]['status'] !== 0, 'bad credentials are refused' );
  assert_eq( 1, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsign WHERE ID = 12' ), 'the record is kept' );
}

// ---------------------------------------------------------------------------------------------
// sign_gmp_review_record
// ---------------------------------------------------------------------------------------------

function test_ge_sign_moves_the_callers_entry_and_returns_the_revision()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $rev = ge_rev();
  $r   = ge_sign( $db, 'first', uuid(), $rev );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_eq( 11, (int) $r['esign_id'] );
  assert_eq( 0, (int) $r['complete'] );
  assert_true( ge_rev() > $rev, 'the row version moved' );
  assert_eq( ge_rev(), (int) $r['revision'], 'the returned revision is the stored one' );
  $row = ge_rows( 'SELECT eSignStatusJson, eSignStatusAll FROM autoflowGMPReportEsign WHERE ID = 11' )[0];
  $j   = json_decode( $row['eSignStatusJson'], true );
  assert_eq( array( ge_names()[5] ), $j['to_sign'], 'only second is left' );
  assert_eq( 1, count( $j['signed'] ) );
  assert_eq( array( ge_names()[3] ), array_keys( $j['signed'][0] ), 'the entry keeps the listed name' );
  assert_eq( array( 'Comment' => 'looks right', 'Decision' => 'Approve', 'timeDate' => '12-11-2026 10:00:00 (UTC)' ), $j['signed'][0][ ge_names()[3] ] );
  assert_eq( 'NO', $row['eSignStatusAll'] );

  $r = ge_sign( $db, 'second', uuid(), (int) $r['revision'], array( 'decision' => 'Reject', 'comment' => '' ) );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_eq( 1, (int) $r['complete'] );
  $row = ge_rows( 'SELECT eSignStatusJson, eSignStatusAll FROM autoflowGMPReportEsign WHERE ID = 11' )[0];
  $j   = json_decode( $row['eSignStatusJson'], true );
  assert_eq( array(), $j['to_sign'] );
  assert_eq( 2, count( $j['signed'] ) );
  assert_eq( 'YES', $row['eSignStatusAll'] );
  assert_eq( 'Reject', $j['signed'][1][ ge_names()[5] ]['Decision'] );
}

function test_ge_sign_refusals()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $rev = ge_rev();
  $before = ge_state();
  assert_eq( 'NOT_PERMITTED', ge_sign( $db, 'second', uuid(), $rev )['outcome'], 'second before first' );
  assert_eq( 'NOT_PERMITTED', ge_sign( $db, 'other', uuid(), $rev )['outcome'], 'a person not listed' );
  assert_eq( 'NOT_PERMITTED', ge_sign( $db, 'owner', uuid(), $rev )['outcome'], 'the run owner does not sign for others' );
  assert_eq( 'NOT_PERMITTED', ge_sign( $db, 'admin', uuid(), $rev )['outcome'], 'an administrator does not sign for others' );
  assert_eq( 'NOT_FOUND', ge_sign( $db, 'first', uuid(), $rev, array(), 999 )['outcome'], 'unknown record' );
  assert_eq( 'NOT_FOUND', ge_sign( $db, 'first', uuid(), $rev, array(), 11, 101 )['outcome'], 'record of another run' );
  assert_eq( 'ALREADY_COMPLETE', ge_sign( $db, 'first', uuid(), ge_rev( 12 ), array(), 12, 101 )['outcome'], 'fully signed record' );
  assert_eq( $before, ge_state(), 'refusals write nothing' );

  $bad = array( 'decision' => '', 'time_date' => '', 'comment' => 5, 'esign_id' => '11' );
  foreach ( $bad as $k => $v )
    assert_eq( 'INVALID_PAYLOAD', ge_sign( $db, 'first', uuid(), $rev, array( $k => $v ) )['outcome'], "bad $k" );
  $p = array( 1, uuid(), $rev, ge_json( array( 'esign_id' => 11, 'autoflow_id' => 100, 'comment' => 'x', 'decision' => 'Approve', 'time_date' => 't', 'extra' => 1 ) ) );
  assert_eq( 'INVALID_PAYLOAD', ge_call( $db, 'sign_gmp_review_record', 'first', $p )[0][0]['outcome'], 'unknown member' );
  assert_eq( 'INVALID_PAYLOAD', ge_call( $db, 'sign_gmp_review_record', 'first', array( 1, 'nope', $rev, $p[3] ) )[0][0]['outcome'], 'request key' );
  assert_eq( 'INVALID_PAYLOAD', ge_call( $db, 'sign_gmp_review_record', 'first', array( 1, uuid(), null, '{}' ) )[0][0]['outcome'], 'no revision' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', ge_call( $db, 'sign_gmp_review_record', 'first', array( 2, uuid(), $rev, $p[3] ) )[0][0]['outcome'], 'contract' );
  assert_eq( 'NOT_PERMITTED', multi( $db, "CALL sign_gmp_review_record( '" . ge_people()['first'][0] . "', 'wrong', 1, '" . uuid() . "', $rev, '{}' )" )[0][0]['outcome'], 'bad credentials' );
  assert_eq( $before, ge_state(), 'invalid requests write nothing' );

  $db->query( 'START TRANSACTION' );
  assert_eq( 'TRANSACTION_ACTIVE', ge_sign( $db, 'first', uuid(), $rev )['outcome'], 'inside a transaction' );
  $db->query( 'ROLLBACK' );
}

function test_ge_sign_refuses_a_stale_copy_and_keeps_the_concurrent_write()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $rev = ge_rev();
  // The web job adds a member to the signature JSON after the client read the record
  $f   = ge_connect();
  $f->query( "UPDATE autoflowGMPReportEsign SET eSignStatusJson = JSON_SET( eSignStatusJson, '$.notified', JSON_ARRAY( '3. Test, first' ) ) WHERE ID = 11" );
  assert_true( ge_rev() > $rev, 'the web write moved the revision' );
  $r = ge_sign( $db, 'first', uuid(), $rev );
  assert_eq( 'STALE_REVISION', $r['outcome'] );
  assert_eq( null, $r['revision'] );
  $j = json_decode( ge_one( 'SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = 11' ), true );
  assert_eq( 2, count( $j['to_sign'] ), 'nothing was signed' );
  // With the fresh revision the signature applies and the web job's member survives
  $r = ge_sign( $db, 'first', uuid(), ge_rev() );
  assert_eq( 'SAVED', $r['outcome'] );
  $j = json_decode( ge_one( 'SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = 11' ), true );
  assert_eq( array( '3. Test, first' ), $j['notified'], 'the web job member is kept' );
  assert_eq( 1, count( $j['signed'] ) );
}

function test_ge_the_old_update_replaced_the_whole_json_from_a_stale_copy()
{
  if ( ge_oracle_dir() === null )
  {
    echo "     (skipped: the oracle SQL could not be exported with git)\n";
    return;
  }
  foreach ( array( 'old' => ge_oracle_name(), 'new' => ge_name() ) as $which => $name )
  {
    ge_seed( $name );
    $f    = ge_connect( 'fixture', $name );
    $copy = ge_one( 'SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = 11', $name );
    $f->query( "UPDATE autoflowGMPReportEsign SET eSignStatusJson = JSON_SET( eSignStatusJson, '$.notified', JSON_ARRAY( 'x' ) ) WHERE ID = 11" );
    $j = json_decode( $copy, true );
    $j['signed'][] = ge_signed_entry( 3 );
    array_shift( $j['to_sign'] );
    ge_legacy_write( $f, ge_json( $j ) );
    $kept = strpos( ge_one( 'SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = 11', $name ), 'notified' ) !== false;
    // The legacy procedure still replaces the JSON on both; the revision-checked sign is the fix
    assert_true( ! $kept, "$which legacy update drops the concurrent member (documented limit of the fallback)" );
  }
}

function ge_legacy_write( $db, $json )
{
  $p = ge_people()['first'];
  multi( $db, "CALL update_gmp_review_record_by_esigner( '{$p[0]}', '{$p[1]}', 11, 100, '" . $db->real_escape_string( $json ) . "', 'NO' )" );
}

function test_ge_sign_replays_the_same_request_and_refuses_a_reused_key()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $rev = ge_rev();
  $key = uuid();
  $a   = ge_sign( $db, 'first', $key, $rev );
  assert_eq( 'SAVED', $a['outcome'] );
  $state = ge_state();
  $b     = ge_sign( $db, 'first', $key, $rev );
  assert_eq( 'REPLAYED', $b['outcome'] );
  assert_eq( $a['revision'], $b['revision'] );
  assert_eq( $state, ge_state(), 'a replay writes nothing' );
  assert_eq( 'KEY_CONFLICT', ge_sign( $db, 'first', $key, $rev, array( 'comment' => 'other' ) )['outcome'], 'same key, other contents' );
  assert_eq( 'KEY_CONFLICT', ge_sign( $db, 'second', $key, $rev )['outcome'], 'same key, another person' );
  assert_eq( $state, ge_state(), 'conflicts write nothing' );
}

function test_ge_two_racing_signatures_from_one_revision_commit_one()
{
  for ( $round = 0; $round < 4; $round++ )
  {
    ge_seed();
    $rev = ge_rev();
    $a   = ge_connect( 'app' );
    $b   = ge_connect( 'app' );
    foreach ( array( $a, $b ) as $c )
    {
      $p   = ge_people()['first'];
      $sql = "CALL sign_gmp_review_record( '{$p[0]}', '{$p[1]}', 1, '" . uuid() . "', $rev, '" . ge_json( array( 'esign_id' => 11, 'autoflow_id' => 100,
             'comment' => 'c', 'decision' => 'Approve', 'time_date' => 't' ) ) . "' )";
      $c->query( $sql, MYSQLI_ASYNC );
    }
    $out = array();
    foreach ( array( $a, $b ) as $c )
    {
      $r = $c->reap_async_query();
      $out[] = $r->fetch_all( MYSQLI_ASSOC )[0]['outcome'];
      $r->free();
    }
    sort( $out );
    assert_eq( 'SAVED', $out[1], "round $round one signature commits" );
    assert_true( in_array( $out[0], array( 'NOT_PERMITTED', 'STALE_REVISION' ) ), "round $round the other is refused: {$out[0]}" );
    $j = json_decode( ge_one( 'SELECT eSignStatusJson FROM autoflowGMPReportEsign WHERE ID = 11' ), true );
    assert_eq( 1, count( $j['signed'] ), "round $round one entry" );
  }
}

// ---------------------------------------------------------------------------------------------
// archive_gmp_review_record
// ---------------------------------------------------------------------------------------------

function test_ge_archive_copies_and_deletes_in_one_call()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $was = ge_rows( 'SELECT ID, autoflowID, autoflowName, operatorListJson, reviewersListJson, approversListJson, smeListJson, eSignStatusJson, eSignStatusAll, createUpdateLogJson FROM autoflowGMPReportEsign WHERE ID = 12' )[0];
  $r   = ge_archive( $db, 'first', uuid(), ge_rev( 12 ) );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_eq( 12, (int) $r['esign_id'] );
  assert_eq( 0, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsign WHERE ID = 12' ), 'the live record is gone' );
  $hist = ge_rows( 'SELECT ID, autoflowID, autoflowName, operatorListJson, reviewersListJson, approversListJson, smeListJson, eSignStatusJson, eSignStatusAll, createUpdateLogJson FROM autoflowGMPReportEsignHistory WHERE ID = 12' );
  assert_eq( array( $was ), $hist, 'the history row holds the record' );
  assert_eq( (int) ge_one( 'SELECT rowVersion FROM autoflowGMPReportEsignHistory WHERE ID = 12' ), (int) $r['revision'] );
  assert_eq( 'ALREADY_ARCHIVED', ge_archive( $db, 'first', uuid(), 1 )['outcome'], 'archived again' );
}

function test_ge_archive_authority_and_state_refusals()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $rev = ge_rev( 12 );
  $before = ge_state();
  assert_eq( 'NOT_PERMITTED', ge_archive( $db, 'other', uuid(), $rev )['outcome'], 'a person who did not sign' );
  assert_eq( 'NOT_COMPLETE', ge_archive( $db, 'owner', uuid(), ge_rev( 11 ), 11, 100 )['outcome'], 'run owner, record not fully signed' );
  assert_eq( 'NOT_PERMITTED', ge_archive( $db, 'second', uuid(), ge_rev( 11 ), 11, 100 )['outcome'], 'a listed person on a record not fully signed' );
  assert_eq( 'NOT_FOUND', ge_archive( $db, 'owner', uuid(), $rev, 999, 101 )['outcome'], 'unknown record' );
  assert_eq( 'STALE_REVISION', ge_archive( $db, 'owner', uuid(), $rev - 1 )['outcome'], 'stale revision' );
  assert_eq( $before, ge_state(), 'refusals write nothing' );
  assert_eq( 'SAVED', ge_archive( $db, 'admin', uuid(), $rev )['outcome'], 'an administrator may archive' );

  ge_seed();
  assert_eq( 'SAVED', ge_archive( $db, 'owner', uuid(), ge_rev( 12 ) )['outcome'], 'the run owner may archive' );
}

function test_ge_archive_replays_the_same_request()
{
  ge_seed();
  $db  = ge_connect( 'app' );
  $rev = ge_rev( 12 );
  $key = uuid();
  $a   = ge_archive( $db, 'second', $key, $rev );
  assert_eq( 'SAVED', $a['outcome'] );
  $state = ge_state();
  $b     = ge_archive( $db, 'second', $key, $rev );
  assert_eq( 'REPLAYED', $b['outcome'] );
  assert_eq( $a['revision'], $b['revision'] );
  assert_eq( 'KEY_CONFLICT', ge_archive( $db, 'first', $key, $rev )['outcome'], 'another person, same key' );
  assert_eq( $state, ge_state(), 'a replay and a conflict write nothing' );
}

function ge_arm( $tbl, $name = null )
{
  $f = ge_connect( 'fixture', $name );
  $f->query( "INSERT INTO ge_fail ( tbl ) VALUES ( '$tbl' )" );
  $f->close();
}

function ge_disarm( $name = null )
{
  $f = ge_connect( 'fixture', $name );
  $f->query( 'DELETE FROM ge_fail' );
  $f->close();
}

function test_ge_archive_is_atomic_when_the_history_copy_or_the_delete_fails()
{
  foreach ( array( 'history', 'live' ) as $tbl )
  {
    ge_seed();
    $db     = ge_connect( 'app' );
    $before = ge_state();
    ge_arm( $tbl );
    $r = ge_archive( $db, 'first', uuid(), ge_rev( 12 ) );
    assert_eq( 'WRITE_FAILED', $r['outcome'], "failure on $tbl" );
    assert_eq( null, $r['revision'] );
    assert_eq( $before, ge_state(), "failure on $tbl leaves the record, no history row and no operation record" );
    assert_eq( 0, (int) $db->query( 'SELECT @@in_transaction' )->fetch_row()[0], 'no transaction is left open' );
    ge_disarm();
    assert_eq( 'SAVED', ge_archive( $db, 'first', uuid(), ge_rev( 12 ) )['outcome'], "the retry after $tbl failure succeeds" );
    assert_eq( 1, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsignHistory WHERE ID = 12' ) );
    assert_eq( 0, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsign WHERE ID = 12' ) );
  }
}

function test_ge_the_old_sequence_lost_the_record_when_the_history_copy_failed()
{
  if ( ge_oracle_dir() === null )
  {
    echo "     (skipped: the oracle SQL could not be exported with git)\n";
    return;
  }
  ge_seed( ge_oracle_name() );
  $db = ge_connect( 'fixture', ge_oracle_name() );
  ge_arm( 'history', ge_oracle_name() );
  assert_true( ge_legacy( $db, 'history', 'first', 12, 101 ) !== 0, 'the history copy fails' );
  assert_eq( 0, ge_legacy( $db, 'delete', 'first', 12, 101 ), 'the old delete still runs' );
  assert_eq( 0, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsign WHERE ID = 12', ge_oracle_name() ), 'the record is gone' );
  assert_eq( 0, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsignHistory WHERE ID = 12', ge_oracle_name() ), 'and there is no history row' );
}

// ---------------------------------------------------------------------------------------------
// Capabilities, revision and grants
// ---------------------------------------------------------------------------------------------

function test_ge_capabilities_and_revision()
{
  ge_seed();
  $db   = ge_connect( 'app' );
  $caps = ge_call( $db, 'gmp_review_capabilities', 'first' )[0];
  assert_eq( array( array( 'outcome' => 'OK', 'operation' => 'sign_gmp_review_record', 'contract_version' => '1' ),
                    array( 'outcome' => 'OK', 'operation' => 'archive_gmp_review_record', 'contract_version' => '1' ) ), $caps );
  $bad = multi( $db, "CALL gmp_review_capabilities( '" . ge_people()['first'][0] . "', 'wrong' )" )[0];
  assert_eq( 'NOT_PERMITTED', $bad[0]['outcome'] );

  $r = ge_call( $db, 'get_gmp_review_revision', 'other', array( 100 ) )[0][0];
  assert_eq( array( 'outcome' => 'OK', 'esign_id' => '11', 'revision' => (string) ge_rev() ), $r );
  assert_eq( 'NOT_FOUND', ge_call( $db, 'get_gmp_review_revision', 'other', array( 555 ) )[0][0]['outcome'] );
  assert_eq( 'NOT_PERMITTED', multi( $db, "CALL get_gmp_review_revision( '" . ge_people()['first'][0] . "', 'wrong', 100 )" )[0][0]['outcome'] );
}

function test_ge_the_application_account_has_no_direct_table_access()
{
  ge_seed();
  $db = ge_connect( 'app' );
  assert_true( ge_throws( function () use ( $db ) { $db->query( 'SELECT * FROM autoflowGMPReportEsign' ); } ), 'no table read' );
  assert_true( ge_throws( function () use ( $db ) { $db->query( 'DELETE FROM autoflowGMPReportEsign' ); } ), 'no table delete' );
  assert_eq( 3, (int) ge_one( 'SELECT COUNT(*) FROM autoflowGMPReportEsign' ), 'the table is intact' );
}

function ge_throws( callable $fn )
{
  try
  {
    $fn();
  }
  catch ( mysqli_sql_exception $e )
  {
    return true;
  }
  return false;
}
