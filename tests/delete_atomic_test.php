<?php
require_once __DIR__ . '/save_lib.php';
// Atomic deletes of a solution, a buffer and an analyte. Run: php tests/run.php da_
// Uses its own database (tests/fixtures/delete_atomic_hooks.sql); assertions on stored state read through a SELECT-only login.

function da_name()
{
  return cfg( 'db' ) . '_da';
}

function da_logins()
{
  return array( 'app'     => array( 'us3t_da_app',     'da-app-pw' ),
                'reader'  => array( 'us3t_da_reader',  'da-reader-pw' ),
                'fixture' => array( 'us3t_da_fixture', 'da-fixture-pw' ),
                'legacy'  => array( 'us3t_da_legacy',  'da-legacy-pw' ) );
}

function da_allowlist()
{
  return array( 'delete_atomic_capabilities', 'delete_solution_atomic', 'delete_buffer_atomic', 'delete_analyte_atomic',
                'get_solution_revision', 'get_buffer_revision', 'get_analyte_revision', 'save_solution' );
}

function da_connect( $who = 'app', $name = null )
{
  return tl_connect( 'da', $who, $name );
}

function da_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
  );
}

function da_insert_people( $root )
{
  tl_insert_people( 'da', $root );
}

function da_grant( $root, $name )
{
  foreach ( da_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . da_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . da_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . da_logins()['legacy'][0] . "'@'%'" );
}

function da_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name = da_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/delete_atomic_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  da_insert_people( $root );
  da_grant( $root, $name );
  foreach ( da_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . da_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . da_name() . '`' );
    foreach ( da_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function da_ids()
{
  return array( 'B1' => '00000000-0000-4000-8000-0000000c0001', 'B2' => '00000000-0000-4000-8000-0000000c0002',
                'B3' => '00000000-0000-4000-8000-0000000c0003',
                'A1' => '00000000-0000-4000-8000-0000000a0001', 'A2' => '00000000-0000-4000-8000-0000000a0002',
                'A3' => '00000000-0000-4000-8000-0000000a0003',
                'S1' => '00000000-0000-4000-8000-0000000e0001', 'S2' => '00000000-0000-4000-8000-0000000e0002',
                'S3' => '00000000-0000-4000-8000-0000000e0003', 'S4' => '00000000-0000-4000-8000-0000000e0004' );
}

// Resets data to the seed: buffers 1 and 3 free, 2 used by solutions 1, 2 and 4; analytes 1 used, 2 and 3 free; solution 1 used by an experiment, 4 by a protocol.
// Every component 1 to 3 of each type has spectrum and extinction profile rows, so a delete of another type or ID shows.
function da_seed()
{
  da_boot();
  $f   = da_connect( 'fixture' );
  $ids = da_ids();
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'bufferLink', 'bufferPerson', 'buffer', 'bufferComponent', 'solutionAnalyte', 'solutionBuffer',
                   'solutionPerson', 'solution', 'analytePerson', 'analyte', 'operationRecord', 'extinctionProfile',
                   'spectrum', 'experimentSolutionChannel', 'experiment', 'channel', 'protocol', 'da_obs', 'da_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  foreach ( array( 1 => 'NaCl', 2 => 'Tris' ) as $id => $d )
    $f->query( "INSERT INTO bufferComponent ( bufferComponentID, units, description, viscosity, density, c_range, gradientForming )
                VALUES ( $id, 'mM', '$d', '0 0 0 0 0 0', '0 0 0 0 0 0', '0.0 - 1000.0 mM', 0 )" );
  foreach ( array( 1 => array( 2, 0 ), 2 => array( 2, 1 ), 3 => array( 3, 1 ) ) as $id => $b )
  {
    $f->query( "INSERT INTO buffer ( bufferID, bufferGUID, description, pH ) VALUES ( $id, '{$ids['B' . $id]}', 'B$id', 7.0 )" );
    $f->query( "INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( $id, {$b[0]}, {$b[1]} )" );
    $f->query( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( $id, 1, 10 ), ( $id, 2, 5 )" );
  }
  foreach ( array( 1 => 2, 2 => 2, 3 => 3 ) as $id => $owner )
  {
    $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, description, vbar ) VALUES ( $id, '{$ids['A' . $id]}', 'A$id', 0.73 )" );
    $f->query( "INSERT INTO analytePerson ( analyteID, personID ) VALUES ( $id, $owner )" );
  }
  foreach ( array( 1 => 2, 2 => 2, 3 => 3, 4 => 2 ) as $id => $owner )
  {
    $f->query( "INSERT INTO solution ( solutionID, solutionGUID, description, commonVbar20, storageTemp, notes )
                VALUES ( $id, '{$ids['S' . $id]}', 'S-$id', 0.73, 4, 'seed' )" );
    $f->query( "INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( $id, $owner )" );
  }
  foreach ( array( 1, 2, 4 ) as $id )
  {
    $f->query( "INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( $id, 2 )" );
    $f->query( "INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( $id, 1, 0.5 )" );
  }
  foreach ( array( 1, 2, 3 ) as $id )
  {
    foreach ( array( 'Buffer', 'Analyte' ) as $type )
      $f->query( "INSERT INTO spectrum ( componentID, componentType, opticsType, lambda, molarCoefficient )
                  VALUES ( $id, '$type', 'Extinction', 280, 1.5 ), ( $id, '$type', 'Extinction', 290, 1.25 )" );
    foreach ( array( 'Buffer', 'Analyte', 'Sample' ) as $type )
      $f->query( "INSERT INTO extinctionProfile ( componentID, componentType, valueType, xml )
                  VALUES ( $id, '$type', 'molarExtinction', '<profile>$type$id</profile>' )" );
  }
  // An experiment that uses solution 1, and a protocol that names solution 4
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $f->query( 'INSERT INTO channel ( channelID, channelGUID ) VALUES ( 1, \'00000000-0000-4000-8000-0000000005a1\' )' );
  $f->query( "INSERT INTO experiment ( experimentID, projectID, runID, instrumentID, dateBegin )
              VALUES ( 1, NULL, 'run-1', 1, '2026-01-01' ), ( 2, NULL, 'run-2', 1, '2026-01-02' )" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->query( 'INSERT INTO experimentSolutionChannel ( experimentID, solutionID, channelID ) VALUES ( 1, 1, 1 )' );
  $f->query( "INSERT INTO protocol ( protocolGUID, description, xml, optimaHost, solution1 )
              VALUES ( '00000000-0000-4000-8000-0000000d0001', 'proto', '', '', 'S-4' )" );
  $f->query( 'DELETE FROM da_obs' );
  $f->query( 'DELETE FROM da_fail' );
  $f->close();
}

function da_call( $db, $proc, $who, $args = array() )
{
  return tl_call( 'da', $db, $proc, $who, $args );
}

function da_sql( $db, $entry, $who, $key, $revision, $id )
{
  $p = da_people()[ $who ];
  return "CALL $entry(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                  array( $p[0], $p[1], 1, $key, $revision, $id ) ) ) . ')';
}

function da_entry( $kind )
{
  return "delete_{$kind}_atomic";
}

function da_table( $kind )
{
  return $kind;
}

function da_key_column( $kind )
{
  return $kind . 'ID';
}

// An atomic delete; returns its one result row
function da_delete( $db, $kind, $who, $key, $revision, $id, $version = 1 )
{
  $p    = da_people()[ $who ];
  $sets = multi( $db, 'CALL ' . da_entry( $kind ) . '(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                                         array( $p[0], $p[1], $version, $key, $revision, $id ) ) ) . ')' );
  assert_eq( 1, count( $sets ), 'one result set' );
  assert_eq( 1, count( $sets[0] ), 'one row' );
  return $sets[0][0];
}

function da_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: da_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'buffer'            => 'SELECT * FROM buffer ORDER BY bufferID',
    'bufferPerson'      => 'SELECT * FROM bufferPerson ORDER BY bufferID',
    'bufferLink'        => 'SELECT * FROM bufferLink ORDER BY bufferID, bufferComponentID',
    'analyte'           => 'SELECT * FROM analyte ORDER BY analyteID',
    'analytePerson'     => 'SELECT * FROM analytePerson ORDER BY analyteID',
    'solution'          => 'SELECT * FROM solution ORDER BY solutionID',
    'solutionBuffer'    => 'SELECT * FROM solutionBuffer ORDER BY solutionID',
    'solutionAnalyte'   => 'SELECT * FROM solutionAnalyte ORDER BY solutionID, analyteID',
    'solutionPerson'    => 'SELECT * FROM solutionPerson ORDER BY solutionID',
    'extinctionProfile' => 'SELECT * FROM extinctionProfile ORDER BY profileID',
    'spectrum'          => 'SELECT * FROM spectrum ORDER BY spectrumID',
    'experimentSolutionChannel' => 'SELECT * FROM experimentSolutionChannel ORDER BY experimentID, solutionID',
    'operationRecord'   => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

function da_count( $sql )
{
  return tl_count( 'da', $sql, true );
}

// The revision the caller would read: the stored row version
function da_rev( $kind, $id )
{
  return da_count( "SELECT rowVersion FROM $kind WHERE {$kind}ID = $id" );
}

function da_obs( $where = '1' )
{
  return tl_obs( 'da', $where );
}

function da_arm( $tbl, $n, $action = 'signal', $sleep = 0, $db = null )
{
  $f = da_connect( 'fixture', $db );
  $f->query( "INSERT INTO da_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function da_disarm( $db = null )
{
  $f = da_connect( 'fixture', $db );
  $f->query( 'DELETE FROM da_fail' );
  $f->close();
}

// Waits until some session of the test database is in the given state
function da_wait_state( $like, $secs = 10 )
{
  $deadline = microtime( true ) + $secs;
  $n        = 0;
  while ( microtime( true ) < $deadline && $n < 1 )
  {
    usleep( 100000 );
    $root = da_connect( 'root' );
    $n    = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state LIKE '$like' AND db = '" . da_name() . "'" );
    $root->close();
  }
  return $n;
}

// Waits until at least $n InnoDB lock waits exist
function da_wait_lock_count( $n, $secs = 10 )
{
  $deadline = microtime( true ) + $secs;
  $have     = 0;
  while ( microtime( true ) < $deadline && $have < $n )
  {
    usleep( 100000 );
    $root = da_connect( 'root' );
    $have = (int) q1( $root, 'SELECT COUNT(*) FROM information_schema.INNODB_LOCK_WAITS' );
    $root->close();
  }
  return $have;
}

// Waits until some session of the test database waits for an InnoDB row lock
function da_wait_lock( $secs = 10 )
{
  $deadline = microtime( true ) + $secs;
  $n        = 0;
  while ( microtime( true ) < $deadline && $n < 1 )
  {
    usleep( 100000 );
    $root = da_connect( 'root' );
    $n    = (int) q1( $root, 'SELECT COUNT(*) FROM information_schema.INNODB_LOCK_WAITS' );
    $root->close();
  }
  return $n;
}

function da_without_claim_trigger( callable $fn )
{
  tl_without_claim_trigger( 'da', $fn );
}

// The state with the rows of one table that match $pred removed
function da_minus( $state, $table, callable $pred )
{
  $state[ $table ] = array_values( array_filter( $state[ $table ], function ( $r ) use ( $pred ) { return ! $pred( $r ); } ) );
  return $state;
}

function da_kinds()
{
  return array( 'solution' => 2, 'buffer' => 1, 'analyte' => 2 );   // kind => a free record owned by Alice
}

// The rows a delete of one record must remove, as predicates per table
function da_removed( $kind, $id )
{
  $type = array( 'solution' => 'Sample', 'buffer' => 'Buffer', 'analyte' => 'Analyte' )[ $kind ];
  $out  = array(
    'extinctionProfile' => function ( $r ) use ( $id, $type ) { return (int) $r['componentID'] === $id && $r['componentType'] === $type; } );
  if ( $kind === 'solution' )
  {
    $out['solution']        = function ( $r ) use ( $id ) { return (int) $r['solutionID'] === $id; };
    $out['solutionBuffer']  = $out['solution'];
    $out['solutionAnalyte'] = $out['solution'];
    $out['solutionPerson']  = $out['solution'];
  }
  elseif ( $kind === 'buffer' )
  {
    $out['buffer']       = function ( $r ) use ( $id ) { return (int) $r['bufferID'] === $id; };
    $out['bufferLink']   = $out['buffer'];
    $out['bufferPerson'] = $out['buffer'];
    $out['spectrum']     = $out['extinctionProfile'];
  }
  else
  {
    $out['analyte']       = function ( $r ) use ( $id ) { return (int) $r['analyteID'] === $id; };
    $out['analytePerson'] = $out['analyte'];
    $out['spectrum']      = $out['extinctionProfile'];
  }
  return $out;
}

function da_expected_after( $before, $kind, $id, $key = null, $row = null )
{
  $after = $before;
  foreach ( da_removed( $kind, $id ) as $table => $pred )
    $after = da_minus( $after, $table, $pred );
  return $after;
}

// Capabilities, successful deletes, orphans

function test_da_capabilities_list_the_deletes_and_refuse_a_bad_credential()
{
  da_seed();
  $db   = da_connect();
  $rows = da_call( $db, 'delete_atomic_capabilities', 'alice' )[0];
  $ops  = array();
  foreach ( $rows as $r )
    $ops[ $r['operation'] ] = array( $r['outcome'], (int) $r['contract_version'] );
  assert_eq( array( 'delete_solution_atomic' => array( 'OK', 1 ), 'delete_buffer_atomic' => array( 'OK', 1 ),
                    'delete_analyte_atomic' => array( 'OK', 1 ), 'delete_model_atomic' => array( 'OK', 1 ),
                    'delete_noise_atomic' => array( 'OK', 1 ), 'delete_project_atomic' => array( 'OK', 1 ) ), $ops, 'operations and versions' );
  $p    = da_people()['alice'];
  $bad  = multi( $db, 'CALL delete_atomic_capabilities(' . sql_literal( $db, $p[0] ) . ", 'wrong')" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credential' );
  assert_eq( null, $bad[0][0]['operation'], 'no operation listed' );
}

function test_da_each_delete_removes_the_record_and_all_its_dependent_rows_and_nothing_else()
{
  foreach ( da_kinds() as $kind => $id )
  {
    da_seed();
    $db     = da_connect();
    $before = da_state();
    $rev    = da_rev( $kind, $id );
    $key    = uuid();
    $row    = da_delete( $db, $kind, 'alice', $key, $rev, $id );
    assert_eq( 'DELETED', $row['outcome'], "$kind outcome" );
    assert_eq( $id, (int) $row['target_id'], "$kind target" );
    assert_eq( $rev, (int) $row['revision'], "$kind revision is the one deleted" );
    $after    = da_state();
    $expected = da_expected_after( $before, $kind, $id );
    $rec      = array_pop( $after['operationRecord'] );
    assert_eq( $expected, $after, "$kind: the record and its dependent rows are gone and every other row is unchanged" );
    assert_eq( "$kind.delete", $rec['kind'], "$kind operation kind" );
    assert_eq( 2, (int) $rec['actingPersonID'], "$kind operation actor" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$kind: no transaction left open" );
  }
}

function test_da_the_legacy_buffer_and_analyte_deletes_remove_their_spectrum_and_extinction_rows()
{
  da_seed();
  $legacy = da_connect( 'legacy' );
  assert_eq( 0, (int) da_call( $legacy, 'delete_buffer', 'alice', array( 1 ) )[0][0]['status'], 'legacy buffer delete' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM spectrum WHERE componentType = 'Buffer' AND componentID = 1" ), 'no buffer spectrum left' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentType = 'Buffer' AND componentID = 1" ), 'no buffer extinction profile left' );
  assert_eq( 2, da_count( "SELECT COUNT(*) FROM spectrum WHERE componentID = 1 AND componentType = 'Analyte'" ), 'the analyte with the same ID keeps its spectrum' );
  assert_eq( 0, (int) da_call( $legacy, 'delete_analyte', 'alice', array( 2 ) )[0][0]['status'], 'legacy analyte delete' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM spectrum WHERE componentType = 'Analyte' AND componentID = 2" ), 'no analyte spectrum left' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentType = 'Analyte' AND componentID = 2" ), 'no analyte extinction profile left' );
  assert_eq( 1, da_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentType = 'Buffer' AND componentID = 2" ), 'the buffer with the same ID keeps its profile' );

  da_seed();
  $db = da_connect();
  assert_eq( 'DELETED', da_delete( $db, 'buffer', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 )['outcome'], 'atomic buffer delete' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM spectrum WHERE componentType = 'Buffer' AND componentID = 1" ), 'no buffer spectrum left' );
  assert_eq( 2, da_count( "SELECT COUNT(*) FROM spectrum WHERE componentID = 1 AND componentType = 'Analyte'" ), 'the analyte with the same ID keeps its spectrum' );
  assert_eq( 'DELETED', da_delete( $db, 'analyte', 'alice', uuid(), da_rev( 'analyte', 2 ), 2 )['outcome'], 'atomic analyte delete' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentType = 'Analyte' AND componentID = 2" ), 'no analyte extinction profile left' );
  assert_eq( 'DELETED', da_delete( $db, 'solution', 'alice', uuid(), da_rev( 'solution', 2 ), 2 )['outcome'], 'atomic solution delete' );
  assert_eq( 0, da_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentType = 'Sample' AND componentID = 2" ), 'no solution extinction profile left' );
}

function test_da_a_delete_keeps_the_constituents_of_a_solution()
{
  da_seed();
  $db = da_connect();
  assert_eq( 'DELETED', da_delete( $db, 'solution', 'alice', uuid(), da_rev( 'solution', 2 ), 2 )['outcome'], 'solution delete' );
  assert_eq( 3, da_count( 'SELECT COUNT(*) FROM buffer' ), 'buffers remain' );
  assert_eq( 3, da_count( 'SELECT COUNT(*) FROM analyte' ), 'analytes remain' );
  assert_eq( 2, da_count( 'SELECT COUNT(*) FROM solutionBuffer' ), 'the other solutions keep their buffer links' );
}

// Stale revision, not found, in use

function test_da_a_stale_revision_is_refused_and_the_current_one_deletes()
{
  foreach ( da_kinds() as $kind => $id )
  {
    da_seed();
    $db  = da_connect();
    $old = da_rev( $kind, $id );
    $f   = da_connect( 'fixture' );
    $f->query( "UPDATE $kind SET description = 'changed elsewhere' WHERE {$kind}ID = $id" );
    $f->close();
    assert_true( da_rev( $kind, $id ) > $old, "$kind: the edit advanced the revision" );
    $before = da_state();
    $row    = da_delete( $db, $kind, 'alice', uuid(), $old, $id );
    assert_eq( 'STALE_REVISION', $row['outcome'], "$kind stale" );
    assert_eq( null, $row['target_id'], "$kind no target on refusal" );
    assert_eq( $before, da_state(), "$kind: a refused delete changed nothing and left no operation record" );
    assert_eq( 'DELETED', da_delete( $db, $kind, 'alice', uuid(), da_rev( $kind, $id ), $id )['outcome'], "$kind: the current revision deletes" );
  }
}

function test_da_a_missing_record_is_not_found_and_leaves_no_record()
{
  da_seed();
  $db     = da_connect();
  $before = da_state();
  foreach ( array( 'solution', 'buffer', 'analyte' ) as $kind )
  {
    $row = da_delete( $db, $kind, 'admin', uuid(), 1, 999 );
    assert_eq( 'NOT_FOUND', $row['outcome'], "$kind missing" );
  }
  assert_eq( $before, da_state(), 'nothing changed' );
}

// A caller without authority gets NOT_PERMITTED whether or not the record exists, and takes no row lock
function test_da_an_unauthorized_caller_is_refused_for_existing_and_missing_ids_without_locking()
{
  da_seed();
  $before = da_state();
  $db     = da_connect();
  $db->query( 'SET innodb_lock_wait_timeout = 2' );
  $b = da_connect( 'fixture' );
  $b->query( 'START TRANSACTION' );
  $b->query( 'SELECT * FROM solution WHERE solutionID = 2 FOR UPDATE' );
  $b->query( 'SELECT * FROM buffer WHERE bufferID = 1 FOR UPDATE' );
  $b->query( 'SELECT * FROM analyte WHERE analyteID = 2 FOR UPDATE' );
  foreach ( array( 'solution' => 2, 'buffer' => 1, 'analyte' => 2 ) as $kind => $id )
    foreach ( array( $id, 999 ) as $target )
      assert_eq( 'NOT_PERMITTED', da_delete( $db, $kind, 'carol', uuid(), 1, $target )['outcome'], "$kind $target as another person" );
  $b->query( 'COMMIT' );
  assert_eq( $before, da_state(), 'nothing changed' );
}

function test_da_a_record_in_use_is_refused_and_nothing_changes()
{
  $cases = array( 'a buffer used by solutions' => array( 'buffer', 2 ), 'an analyte used by solutions' => array( 'analyte', 1 ),
                  'a solution used by an experiment' => array( 'solution', 1 ), 'a solution named by a protocol' => array( 'solution', 4 ) );
  foreach ( $cases as $label => $c )
  {
    list( $kind, $id ) = $c;
    da_seed();
    $db     = da_connect();
    $before = da_state();
    $row    = da_delete( $db, $kind, 'alice', uuid(), da_rev( $kind, $id ), $id );
    assert_eq( 'IN_USE', $row['outcome'], $label );
    assert_eq( $before, da_state(), "$label: nothing changed, no operation record" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$label: no transaction left open" );
  }
}

function test_da_a_record_becomes_deletable_once_the_use_is_gone()
{
  da_seed();
  $db = da_connect();
  assert_eq( 'IN_USE', da_delete( $db, 'solution', 'alice', uuid(), da_rev( 'solution', 1 ), 1 )['outcome'], 'in use by the experiment' );
  $f = da_connect( 'fixture' );
  $f->query( 'DELETE FROM experimentSolutionChannel' );
  $f->close();
  assert_eq( 'DELETED', da_delete( $db, 'solution', 'alice', uuid(), da_rev( 'solution', 1 ), 1 )['outcome'], 'deleted after the experiment link is gone' );
}

// Replay and key conflicts

function test_da_a_repeated_request_returns_the_original_result_and_changes_nothing()
{
  foreach ( da_kinds() as $kind => $id )
  {
    da_seed();
    $db    = da_connect();
    $key   = uuid();
    $rev   = da_rev( $kind, $id );
    $first = da_delete( $db, $kind, 'alice', $key, $rev, $id );
    assert_eq( 'DELETED', $first['outcome'], "$kind first" );
    $state = da_state();
    $again = da_delete( $db, $kind, 'alice', $key, $rev, $id );
    assert_eq( 'REPLAYED', $again['outcome'], "$kind replay" );
    assert_eq( array( $first['target_id'], $first['revision'] ), array( $again['target_id'], $again['revision'] ), "$kind same identity and revision" );
    assert_eq( $state, da_state(), "$kind: the replay changed nothing" );
    assert_eq( 1, da_count( "SELECT COUNT(*) FROM operationRecord WHERE kind = '$kind.delete'" ), "$kind one record" );
  }
}

function test_da_a_replay_after_the_record_was_recreated_does_not_delete_again()
{
  da_seed();
  $db  = da_connect();
  $key = uuid();
  $rev = da_rev( 'solution', 2 );
  assert_eq( 'DELETED', da_delete( $db, 'solution', 'alice', $key, $rev, 2 )['outcome'], 'first' );
  $f = da_connect( 'fixture' );
  $f->query( "INSERT INTO solution ( solutionID, solutionGUID, description ) VALUES ( 2, UUID(), 'reused id' )" );
  $f->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 2, 2 )' );
  $f->close();
  assert_eq( 'REPLAYED', da_delete( $db, 'solution', 'alice', $key, $rev, 2 )['outcome'], 'replay' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' ), 'the new row is untouched by the replay' );
}

function test_da_the_same_key_for_other_contents_or_another_person_conflicts()
{
  da_seed();
  $db  = da_connect();
  $key = uuid();
  $rev = da_rev( 'buffer', 1 );
  assert_eq( 'DELETED', da_delete( $db, 'buffer', 'alice', $key, $rev, 1 )['outcome'], 'first' );
  $state = da_state();
  assert_eq( 'KEY_CONFLICT', da_delete( $db, 'buffer', 'alice', $key, $rev + 1, 1 )['outcome'], 'another revision' );
  assert_eq( 'KEY_CONFLICT', da_delete( $db, 'buffer', 'alice', $key, $rev, 3 )['outcome'], 'another record' );
  assert_eq( 'KEY_CONFLICT', da_delete( $db, 'analyte', 'alice', $key, $rev, 1 )['outcome'], 'another kind' );
  assert_eq( 'KEY_CONFLICT', da_delete( $db, 'buffer', 'admin', $key, $rev, 1 )['outcome'], 'another person' );
  assert_eq( $state, da_state(), 'conflicts changed nothing' );
}

function test_da_a_replay_needs_valid_credentials()
{
  da_seed();
  $db  = da_connect();
  $key = uuid();
  $rev = da_rev( 'analyte', 2 );
  assert_eq( 'DELETED', da_delete( $db, 'analyte', 'alice', $key, $rev, 2 )['outcome'], 'first' );
  $p   = da_people()['alice'];
  $row = multi( $db, 'CALL delete_analyte_atomic(' . implode( ', ', array( sql_literal( $db, $p[0] ), "'wrong'", 1, sql_literal( $db, $key ), $rev, 2 ) ) . ')' )[0][0];
  assert_eq( 'NOT_PERMITTED', $row['outcome'], 'a wrong password is not given the earlier result' );
}

// Authority: the same decisions as the legacy procedures

function da_legacy_class( $status )
{
  if ( $status === 0 )
    return 'DELETED';
  if ( in_array( $status, array( 516, 517, 518 ), true ) )
    return 'IN_USE';
  if ( in_array( $status, array( 501, 504, 511 ), true ) )
    return 'NOT_FOUND';
  return 'NOT_PERMITTED';
}

function test_da_permissions_equal_the_legacy_procedures()
{
  $targets = array( 'solution' => array( 1, 2, 3, 4, 999 ), 'buffer' => array( 1, 2, 3, 999 ), 'analyte' => array( 1, 2, 3, 999 ) );
  $who     = array( 'alice', 'carol', 'admin', 'zero' );
  $cases   = 0;
  $classes = array();
  foreach ( $targets as $kind => $ids )
    foreach ( $ids as $id )
      foreach ( array_merge( $who, array( 'alice-bad-password' ) ) as $person )
      {
        $actor = $person === 'alice-bad-password' ? 'alice' : $person;
        $pw    = $person === 'alice-bad-password' ? 'wrong' : null;

        da_seed();
        $legacy = da_connect( 'legacy' );
        $p      = da_people()[ $actor ];
        $sets   = multi( $legacy, "CALL delete_$kind(" . sql_literal( $legacy, $p[0] ) . ', ' . sql_literal( $legacy, $pw ?? $p[1] ) . ", $id)" );
        $expect = da_legacy_class( (int) $sets[0][0]['status'] );
        $legacy->close();

        da_seed();
        $db  = da_connect();
        $rev = $id === 999 ? 1 : da_rev( $kind, $id );
        $row = multi( $db, 'CALL ' . da_entry( $kind ) . '(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                       array( $p[0], $pw ?? $p[1], 1, uuid(), $rev, $id ) ) ) . ')' )[0][0];
        // Only an administrator is told that a record does not exist; the legacy check tells every caller
        if ( $id === 999 && $actor !== 'admin' )
          $expect = 'NOT_PERMITTED';
        assert_eq( $expect, $row['outcome'], "$kind $id as $person" );
        $classes[ $expect ] = true;
        $cases++;
        $db->close();
      }
  assert_true( $cases >= 60, 'the matrix is large enough' );
  foreach ( array( 'DELETED', 'IN_USE', 'NOT_FOUND', 'NOT_PERMITTED' ) as $c )
    assert_true( isset( $classes[ $c ] ), "the matrix holds a $c case" );
}

function test_da_invalid_requests_are_refused_without_a_write()
{
  da_seed();
  $db     = da_connect();
  $before = da_state();
  $rev    = da_rev( 'buffer', 1 );
  assert_eq( 'INVALID_PAYLOAD', da_delete( $db, 'buffer', 'alice', 'not-a-guid', $rev, 1 )['outcome'], 'bad key' );
  assert_eq( 'INVALID_PAYLOAD', da_delete( $db, 'buffer', 'alice', null, $rev, 1 )['outcome'], 'no key' );
  assert_eq( 'INVALID_PAYLOAD', da_delete( $db, 'buffer', 'alice', uuid(), null, 1 )['outcome'], 'no revision' );
  assert_eq( 'INVALID_PAYLOAD', da_delete( $db, 'buffer', 'alice', uuid(), $rev, 0 )['outcome'], 'zero ID' );
  assert_eq( 'INVALID_PAYLOAD', da_delete( $db, 'buffer', 'alice', uuid(), $rev, null )['outcome'], 'no ID' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', da_delete( $db, 'buffer', 'alice', uuid(), $rev, 1, 2 )['outcome'], 'contract version 2' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', da_delete( $db, 'buffer', 'alice', uuid(), $rev, 1, 0 )['outcome'], 'contract version 0' );
  assert_eq( $before, da_state(), 'nothing changed' );
  assert_eq( 0, count( da_obs( "tbl <> 'operationRecord'" ) ), 'no write to any record table' );
}

function test_da_the_execute_only_account_deletes_and_cannot_write_directly()
{
  da_seed();
  $db = da_connect();
  assert_eq( 'DELETED', da_delete( $db, 'buffer', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 )['outcome'], 'delete under the allowlist' );
  $before = da_state();
  foreach ( array( 'DELETE FROM buffer', 'DELETE FROM solution', 'DELETE FROM analyte', 'DELETE FROM spectrum', 'DELETE FROM extinctionProfile',
                   'DELETE FROM solutionBuffer', 'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, tl_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { da_call( $db, 'delete_atomic_core', 'alice', array( 'buffer', 1, uuid(), 1, 1 ) ); } ), 'the shared body is not callable' );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { da_call( $db, 'delete_solution', 'alice', array( 2 ) ); } ), 'the legacy delete is not on the allowlist' );
  assert_eq( $before, da_state(), 'refused calls changed nothing' );
}

// Atomicity: a failure at every write leaves the previous state

function da_failure_points()
{
  return array(
    'solution' => array( array( 'operationRecord', 1 ), array( 'solutionBuffer', 1 ), array( 'solutionAnalyte', 1 ), array( 'solutionPerson', 1 ),
                         array( 'extinctionProfile', 1 ), array( 'solution', 1 ), array( 'operationRecord', 2 ) ),
    'buffer'   => array( array( 'operationRecord', 1 ), array( 'bufferLink', 1 ), array( 'bufferLink', 2 ), array( 'bufferPerson', 1 ),
                         array( 'extinctionProfile', 1 ), array( 'spectrum', 1 ), array( 'spectrum', 2 ), array( 'buffer', 1 ), array( 'operationRecord', 2 ) ),
    'analyte'  => array( array( 'operationRecord', 1 ), array( 'analytePerson', 1 ), array( 'extinctionProfile', 1 ), array( 'spectrum', 1 ),
                         array( 'spectrum', 2 ), array( 'analyte', 1 ), array( 'operationRecord', 2 ) ),
  );
}

function test_da_a_failure_at_every_write_leaves_the_complete_previous_state()
{
  foreach ( da_failure_points() as $kind => $points )
    foreach ( $points as $pt )
    {
      list( $tbl, $n ) = $pt;
      $id = da_kinds()[ $kind ];
      da_seed();
      $db     = da_connect();
      $rev    = da_rev( $kind, $id );
      $before = da_state();
      da_arm( $tbl, $n );
      $row = da_delete( $db, $kind, 'alice', uuid(), $rev, $id );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$kind failing write $n on $tbl" );
      assert_eq( null, $row['target_id'], "$kind $tbl#$n no identity" );
      assert_eq( $before, da_state(), "$kind $tbl#$n: the complete previous state, no operation record" );
      assert_true( count( da_obs( "tbl = '$tbl'" ) ) >= $n, "$kind $tbl#$n: the observation log shows the writes that happened" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$kind $tbl#$n: no transaction left open" );
      da_disarm();
      assert_eq( 'DELETED', da_delete( $db, $kind, 'alice', uuid(), $rev, $id )['outcome'], "$kind $tbl#$n: a clean retry deletes" );
    }
}

function test_da_every_write_is_attributed_to_the_verified_person()
{
  da_seed();
  $db = da_connect();
  assert_eq( 'DELETED', da_delete( $db, 'solution', 'admin', uuid(), da_rev( 'solution', 2 ), 2 )['outcome'], 'admin deletes alice\'s solution' );
  $rows = da_obs();
  assert_true( count( $rows ) >= 5, 'writes were observed' );
  foreach ( $rows as $r )
    assert_eq( 4, (int) $r['actor'], "{$r['tbl']} {$r['op']} attributed to the admin" );
}

// The original defect: the legacy delete_solution is half done when a later statement fails
function test_da_the_legacy_delete_solution_is_no_longer_half_done_after_a_failure()
{
  foreach ( array( 'solutionAnalyte', 'solutionPerson', 'solution' ) as $tbl )
  {
    da_seed();
    $db     = da_connect( 'legacy' );
    $before = da_state();
    da_arm( $tbl, 1 );
    $code = tl_error_code( function () use ( $db ) { da_call( $db, 'delete_solution', 'alice', array( 2 ) ); } );
    assert_true( $code !== 0, "the failure at $tbl is reported" );
    assert_eq( $before, da_state(), "failure at $tbl: the solution, its buffer link and its analytes are all still there" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "failure at $tbl: no transaction left open" );
    da_disarm();
    assert_eq( 0, (int) da_call( $db, 'delete_solution', 'alice', array( 2 ) )[0][0]['status'], "failure at $tbl: a clean retry deletes" );
    assert_eq( 0, da_count( 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' ), 'gone' );
  }
}

function test_da_the_legacy_delete_solution_keeps_its_results()
{
  da_seed();
  $db = da_connect( 'legacy' );
  assert_eq( 518, (int) da_call( $db, 'delete_solution', 'alice', array( 1 ) )[0][0]['status'], 'used by an experiment' );
  assert_eq( 518, (int) da_call( $db, 'delete_solution', 'alice', array( 4 ) )[0][0]['status'], 'named by a protocol' );
  assert_eq( 511, (int) da_call( $db, 'delete_solution', 'alice', array( 999 ) )[0][0]['status'], 'missing' );
  assert_true( (int) da_call( $db, 'delete_solution', 'carol', array( 2 ) )[0][0]['status'] > 0, 'another person is refused' );
  assert_eq( 4, da_count( 'SELECT COUNT(*) FROM solution' ), 'none of those deleted anything' );
  assert_eq( 0, (int) da_call( $db, 'delete_solution', 'alice', array( 2 ) )[0][0]['status'], 'a free one deletes' );
  assert_eq( 0, (int) da_call( $db, 'delete_solution', 'admin', array( 3 ) )[0][0]['status'], 'an administrator deletes another person\'s' );
  assert_eq( 0, da_count( 'SELECT COUNT(*) FROM solutionBuffer WHERE solutionID IN ( 2, 3 )' ), 'its links went with it' );
}

// Races, with a second connection

// The delete holds its locks (asleep in its first child delete) while another session adds an experiment link:
// the link waits for the delete and then fails its foreign key, so no link is silently removed.
function da_race_link_added_during_delete( $useAtomic )
{
  da_seed();
  $a = da_connect( $useAtomic ? 'app' : 'legacy' );
  $b = da_connect( 'fixture' );
  da_arm( 'solutionBuffer', 1, 'sleep', 3 );
  $rev = da_rev( 'solution', 2 );
  tl_async( $a, $useAtomic ? da_sql( $a, 'delete_solution_atomic', 'alice', uuid(), $rev, 2 )
                           : "CALL delete_solution('" . da_people()['alice'][0] . "', 'analyst-pw', 2)" );
  assert_true( da_wait_state( 'User sleep' ) >= 1, 'the delete is asleep inside its first child delete' );
  $err = tl_error_code( function () use ( $b ) { $b->query( 'SET innodb_lock_wait_timeout = 20' ); $b->query( 'INSERT INTO experimentSolutionChannel ( experimentID, solutionID, channelID ) VALUES ( 2, 2, 1 )' ); } );
  $row = tl_reap( $a )[0];
  da_disarm();
  return array( $row, $err );
}

function test_da_a_link_added_while_a_solution_is_being_deleted_is_refused_not_silently_removed()
{
  list( $row, $err ) = da_race_link_added_during_delete( true );
  assert_eq( 'DELETED', $row['outcome'], 'the delete completes' );
  assert_eq( 1452, $err, 'the late link fails its foreign key instead of being cascaded away' );
  assert_eq( 0, da_count( 'SELECT COUNT(*) FROM experimentSolutionChannel WHERE solutionID = 2' ), 'no link to the deleted solution' );
}

function test_da_a_link_added_while_the_legacy_delete_solution_runs_is_refused_not_silently_removed()
{
  list( $row, $err ) = da_race_link_added_during_delete( false );
  assert_eq( 0, (int) $row['status'], 'the delete completes' );
  assert_eq( 1452, $err, 'the late link fails its foreign key instead of being cascaded away' );
  assert_eq( 0, da_count( 'SELECT COUNT(*) FROM experimentSolutionChannel WHERE solutionID = 2' ), 'no link to the deleted solution' );
}

// A legacy delete that finds its row gone after the permission check answers OK, as the base procedure did
function test_da_a_legacy_delete_whose_row_is_deleted_meanwhile_answers_ok()
{
  $cases = array(
    'delete_solution' => array( 2, array( 'DELETE FROM solutionBuffer WHERE solutionID = 2', 'DELETE FROM solutionAnalyte WHERE solutionID = 2',
                                          'DELETE FROM solutionPerson WHERE solutionID = 2', 'DELETE FROM solution WHERE solutionID = 2' ) ),
    'delete_buffer'   => array( 1, array( 'DELETE FROM bufferLink WHERE bufferID = 1', 'DELETE FROM bufferPerson WHERE bufferID = 1',
                                          'DELETE FROM buffer WHERE bufferID = 1' ) ),
    'delete_analyte'  => array( 2, array( 'DELETE FROM analytePerson WHERE analyteID = 2', 'DELETE FROM analyte WHERE analyteID = 2' ) ),
  );
  foreach ( $cases as $proc => $case )
  {
    da_seed();
    $a = da_connect( 'legacy' );
    $b = da_connect( 'fixture' );
    $b->query( 'START TRANSACTION' );
    foreach ( $case[1] as $sql )
      $b->query( $sql );
    $p = da_people()['alice'];
    tl_async( $a, "CALL $proc('{$p[0]}', '{$p[1]}', {$case[0]})" );
    assert_true( da_wait_lock() >= 1, "$proc waits for the uncommitted delete" );
    $b->query( 'COMMIT' );
    assert_eq( 0, (int) tl_reap( $a )[0]['status'], "$proc: the row is already gone" );
  }
}

// The other order: the link is added first and not yet committed; the delete waits for it and then refuses
function da_race_link_committed_before_delete( $useAtomic )
{
  da_seed();
  $a = da_connect( $useAtomic ? 'app' : 'legacy' );
  $b = da_connect( 'fixture' );
  $b->query( 'START TRANSACTION' );
  $b->query( 'INSERT INTO experimentSolutionChannel ( experimentID, solutionID, channelID ) VALUES ( 2, 2, 1 )' );
  $rev = da_rev( 'solution', 2 );
  tl_async( $a, $useAtomic ? da_sql( $a, 'delete_solution_atomic', 'alice', uuid(), $rev, 2 )
                           : "CALL delete_solution('" . da_people()['alice'][0] . "', 'analyst-pw', 2)" );
  assert_true( da_wait_lock() >= 1, 'the delete waits for the uncommitted link' );
  $b->query( 'COMMIT' );
  return tl_reap( $a )[0];
}

function test_da_a_link_committed_during_a_solution_delete_makes_it_in_use()
{
  $row = da_race_link_committed_before_delete( true );
  assert_eq( 'IN_USE', $row['outcome'], 'refused' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM experimentSolutionChannel WHERE solutionID = 2' ), 'the link is kept' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' ), 'the solution is kept' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM solutionBuffer WHERE solutionID = 2' ), 'its buffer link is kept' );
}

function test_da_a_link_committed_during_the_legacy_delete_solution_makes_it_in_use()
{
  $row = da_race_link_committed_before_delete( false );
  assert_eq( 518, (int) $row['status'], 'refused' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM experimentSolutionChannel WHERE solutionID = 2' ), 'the link is kept' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' ), 'the solution is kept' );
}

// The original procedure, loaded from the SQL this branch started from, loses the link: the check and the delete are apart
function test_da_negative_control_the_original_delete_solution_silently_removes_a_late_link()
{
  $base = env( 'US3_TEST_BASE_SQL_DIR', '' );
  if ( $base === '' )
  {
    echo "     (skipped: US3_TEST_BASE_SQL_DIR not set)\n";
    return;
  }
  $name = da_name() . '_nc';
  load_instance( $name, null, $base );
  $root = da_connect( 'root', $name );
  $root->query( 'CREATE TABLE IF NOT EXISTS operationRecord ( operationID CHAR(36) NOT NULL )' );
  mysql_cli( $name, __DIR__ . '/fixtures/delete_atomic_hooks.sql' );
  da_insert_people( $root );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( 'INSERT INTO channel ( channelID, channelGUID ) VALUES ( 1, \'00000000-0000-4000-8000-0000000005a1\' )' );
  $root->query( "INSERT INTO experiment ( experimentID, projectID, runID, instrumentID, dateBegin ) VALUES ( 2, NULL, 'run-2', 1, '2026-01-02' )" );
  $root->query( "INSERT INTO solution ( solutionID, solutionGUID, description ) VALUES ( 2, '00000000-0000-4000-8000-0000000e0002', 'S-2' )" );
  $root->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 2, 2 )' );
  $root->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 2, 2 )' );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 2, '00000000-0000-4000-8000-0000000c0002', 'B2' )" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->query( "INSERT INTO da_fail ( tbl, n, action, sleep_s ) VALUES ( 'solutionBuffer', 1, 'sleep', 3 )" );

  $a = da_connect( 'root', $name );
  $b = da_connect( 'root', $name );
  // The original takes the caller from the session, so an administrator (who needs no ownership row) runs it
  tl_async( $a, "CALL delete_solution('" . da_people()['admin'][0] . "', 'admin-pw', 2)" );
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    usleep( 100000 );
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep' AND db = '$name'" );
  }
  assert_true( $asleep >= 1, 'the original delete is asleep after its check' );
  $b->query( 'INSERT INTO experimentSolutionChannel ( experimentID, solutionID, channelID ) VALUES ( 2, 2, 1 )' );
  tl_reap( $a );
  $links = (int) q1( $root, 'SELECT COUNT(*) FROM experimentSolutionChannel WHERE solutionID = 2' );
  $sols  = (int) q1( $root, 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' );
  $root->query( "DROP DATABASE `$name`" );
  assert_eq( array( 0, 0 ), array( $links, $sols ), 'the original deleted the solution and the cascade removed the link that was added after its check' );
}

function da_solution_save_sql( $db, $buffer_guid, $key )
{
  $ids  = da_ids();
  $body = array( 'intent' => 'create', 'solution_guid' => uuid(), 'owner_id' => 2,
                 'fields' => (object) array( 'description' => 'S-race', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' ),
                 'constituents' => (object) array( 'buffer_guid' => $buffer_guid,
                                                   'upsert' => array( array( 'analyte_guid' => $ids['A2'], 'amount' => '0.5' ) ) ) );
  $p = da_people()['alice'];
  return 'CALL save_solution(' . implode( ', ', array( sql_literal( $db, $p[0] ), sql_literal( $db, $p[1] ), 1, sql_literal( $db, $key ), 'NULL',
                                                         sql_literal( $db, json_encode( $body ) ) ) ) . ')';
}

// A solution save that attaches the buffer while the buffer is being deleted: the save waits for the buffer lock
// and then finds the buffer gone, so no solution is left naming a missing buffer
function test_da_a_solution_save_cannot_attach_a_buffer_that_is_being_deleted()
{
  da_seed();
  $ids = da_ids();
  $a   = da_connect();
  $b   = da_connect();
  da_arm( 'bufferLink', 1, 'sleep', 3 );
  tl_async( $a, da_sql( $a, 'delete_buffer_atomic', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 ) );
  assert_true( da_wait_state( 'User sleep' ) >= 1, 'the delete is asleep inside its first write' );
  tl_async( $b, da_solution_save_sql( $b, $ids['B1'], uuid() ) );
  $ra = tl_reap( $a )[0];
  $rb = tl_reap( $b )[0];
  da_disarm();
  assert_eq( 'DELETED', $ra['outcome'], 'the delete completes' );
  assert_eq( 'CONSTITUENT_NOT_FOUND', $rb['outcome'], 'the save finds the buffer gone' );
  assert_eq( 0, da_count( 'SELECT COUNT(*) FROM solutionBuffer WHERE bufferID = 1' ), 'no solution names the deleted buffer' );
}

// Saves racing a buffer delete without a pause: a save either wins and the delete is refused, or finds the buffer gone
function test_da_solution_saves_racing_a_buffer_delete_never_report_a_write_failure()
{
  da_boot();
  da_without_claim_trigger( function () {
    for ( $round = 0; $round < 10; $round++ )
    {
      da_seed();
      $ids = da_ids();
      $d = da_connect();
      tl_async( $d, da_sql( $d, 'delete_buffer_atomic', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 ) );
      // The saves start while the delete runs, so some read the buffer just as the delete commits
      $saves = array();
      for ( $i = 0; $i < 8; $i++ )
      {
        usleep( 300 );
        $saves[ $i ] = da_connect();
        tl_async( $saves[ $i ], da_solution_save_sql( $saves[ $i ], $ids['B1'], uuid() ) );
      }
      $out = array();
      foreach ( $saves as $db )
        $out[] = tl_reap( $db )[0]['outcome'];
      $rd = tl_reap( $d )[0]['outcome'];
      foreach ( $out as $o )
        assert_true( in_array( $o, array( 'SAVED', 'CONSTITUENT_NOT_FOUND' ), true ), "round $round: a save reports $o" );
      if ( $rd === 'DELETED' )
        assert_eq( array( 0, 0 ), array( count( array_diff( $out, array( 'CONSTITUENT_NOT_FOUND' ) ) ),
                                         da_count( 'SELECT COUNT(*) FROM solutionBuffer WHERE bufferID = 1' ) ), "round $round: no save or link names the deleted buffer" );
      else
        assert_eq( 'IN_USE', $rd, "round $round: a refused delete is IN_USE" );
    }
  } );
}

// The save commits first: the delete then finds the buffer in use
function test_da_a_buffer_attached_by_a_solution_save_in_progress_makes_the_delete_refuse()
{
  da_seed();
  $ids = da_ids();
  $a   = da_connect();
  $b   = da_connect();
  da_arm( 'solution', 1, 'sleep', 3 );
  tl_async( $a, da_solution_save_sql( $a, $ids['B1'], uuid() ) );
  assert_true( da_wait_state( 'User sleep' ) >= 1, 'the save is asleep inside its solution write' );
  tl_async( $b, da_sql( $b, 'delete_buffer_atomic', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 ) );
  $ra = tl_reap( $a )[0];
  $rb = tl_reap( $b )[0];
  da_disarm();
  assert_eq( 'SAVED', $ra['outcome'], 'the save completes' );
  assert_eq( 'IN_USE', $rb['outcome'], 'the delete finds the buffer in use' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM buffer WHERE bufferID = 1' ), 'the buffer is kept' );
}

function test_da_concurrent_identical_requests_delete_once()
{
  da_without_claim_trigger( function () {
    foreach ( da_kinds() as $kind => $id )
      for ( $round = 0; $round < 3; $round++ )
      {
        da_seed();
        $a   = da_connect();
        $b   = da_connect();
        $sql = da_sql( $a, da_entry( $kind ), 'alice', $key = uuid(), da_rev( $kind, $id ), $id );
        tl_async( $a, $sql );
        tl_async( $b, $sql );
        $ra = tl_reap( $a )[0];
        $rb = tl_reap( $b )[0];
        $o  = array( $ra['outcome'], $rb['outcome'] );
        sort( $o );
        assert_eq( array( 'DELETED', 'REPLAYED' ), $o, "$kind round $round outcomes" );
        assert_eq( array( $ra['target_id'], $ra['revision'] ), array( $rb['target_id'], $rb['revision'] ), "$kind round $round same result" );
        assert_eq( 1, da_count( "SELECT COUNT(*) FROM operationRecord WHERE kind = '$kind.delete'" ), "$kind round $round one record" );
      }
  } );
}

function test_da_two_deletes_of_the_same_record_with_different_keys_delete_once()
{
  da_without_claim_trigger( function () {
    foreach ( da_kinds() as $kind => $id )
    {
      da_seed();
      $a   = da_connect();
      $b   = da_connect();
      $rev = da_rev( $kind, $id );
      tl_async( $a, da_sql( $a, da_entry( $kind ), 'alice', uuid(), $rev, $id ) );
      tl_async( $b, da_sql( $b, da_entry( $kind ), 'alice', uuid(), $rev, $id ) );
      $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
      sort( $o );
      assert_eq( 'DELETED', $o[0], "$kind: one deletes" );
      assert_true( in_array( $o[1], array( 'NOT_FOUND', 'NOT_PERMITTED' ), true ), "$kind: the other finds it gone ({$o[1]})" );
    }
  } );
}

// A delete and an edit from one revision: one wins, neither deadlocks
function test_da_a_delete_racing_a_solution_edit_from_one_revision_has_one_winner_and_no_deadlock()
{
  da_without_claim_trigger( function () {
    $ids = da_ids();
    for ( $round = 0; $round < 6; $round++ )
    {
      da_seed();
      $a    = da_connect();
      $b    = da_connect();
      $rev  = da_rev( 'solution', 2 );
      $edit = array( 'intent' => 'edit', 'solution_guid' => $ids['S2'], 'owner_id' => 2,
                     'fields' => (object) array( 'notes' => "edited $round" ), 'constituents' => (object) array() );
      $p    = da_people()['alice'];
      tl_async( $a, da_sql( $a, 'delete_solution_atomic', 'alice', uuid(), $rev, 2 ) );
      tl_async( $b, 'CALL save_solution(' . implode( ', ', array( sql_literal( $b, $p[0] ), sql_literal( $b, $p[1] ), 1, sql_literal( $b, uuid() ), $rev,
                                                                  sql_literal( $b, json_encode( $edit ) ) ) ) . ')' );
      $ra = tl_reap( $a )[0]['outcome'];
      $rb = tl_reap( $b )[0]['outcome'];
      $ok = ( $ra === 'DELETED' && $rb === 'NOT_FOUND' ) || ( $ra === 'STALE_REVISION' && $rb === 'SAVED' );
      assert_true( $ok, "round $round: one winner ($ra, $rb)" );
      assert_eq( $ra === 'DELETED' ? 0 : 1, da_count( 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' ), "round $round: the stored state is the winner's" );
    }
  } );
}

// A solution delete and a delete of its buffer's other user, and an analyte delete, in both orders: no deadlock
function test_da_deletes_of_a_solution_and_its_constituents_do_not_deadlock()
{
  da_without_claim_trigger( function () {
    for ( $round = 0; $round < 6; $round++ )
    {
      da_seed();
      $f = da_connect( 'fixture' );
      // Solution 2 is the only user of buffer 1 and analyte 2
      $f->query( 'DELETE FROM solutionBuffer WHERE solutionID = 2' );
      $f->query( 'DELETE FROM solutionAnalyte WHERE solutionID = 2' );
      $f->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 2, 1 )' );
      $f->query( 'INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 2, 2, 0.5 )' );
      $f->close();
      $a = da_connect();
      $b = da_connect();
      $c = da_connect();
      tl_async( $a, da_sql( $a, 'delete_solution_atomic', 'alice', uuid(), da_rev( 'solution', 2 ), 2 ) );
      tl_async( $b, da_sql( $b, 'delete_buffer_atomic', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 ) );
      tl_async( $c, da_sql( $c, 'delete_analyte_atomic', 'alice', uuid(), da_rev( 'analyte', 2 ), 2 ) );
      $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'], tl_reap( $c )[0]['outcome'] );
      foreach ( $o as $x )
        assert_true( in_array( $x, array( 'DELETED', 'IN_USE' ), true ), "round $round: only DELETED or IN_USE ($x)" );
      assert_eq( 'DELETED', $o[0], "round $round: the solution delete wins or waits but completes" );
    }
  } );
}

// The solution delete holds its link rows when a buffer or analyte delete reaches the same link by its other index:
// the solution delete locks the buffer and analyte rows first, so the second delete queues and neither is lost
function test_da_a_solution_delete_and_a_constituent_delete_queue_instead_of_deadlocking()
{
  da_boot();
  da_without_claim_trigger( function () {
    foreach ( array( 'buffer' => 1, 'analyte' => 2 ) as $kind => $id )
    {
      da_seed();
      $f = da_connect( 'fixture' );
      $f->query( 'DELETE FROM solutionBuffer WHERE solutionID = 2' );
      $f->query( 'DELETE FROM solutionAnalyte WHERE solutionID = 2' );
      $f->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 2, 1 )' );
      $f->query( 'INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 2, 2, 0.5 )' );
      // Holds the owner row so the solution delete stops after it has read its link rows under lock
      $f->query( 'START TRANSACTION' );
      $f->query( 'SELECT COUNT(*) FROM solutionPerson WHERE solutionID = 2 FOR UPDATE' );
      $a = da_connect();
      $b = da_connect();
      tl_async( $a, da_sql( $a, 'delete_solution_atomic', 'alice', uuid(), da_rev( 'solution', 2 ), 2 ) );
      assert_true( da_wait_lock() >= 1, "$kind: the solution delete waits for the owner row" );
      tl_async( $b, da_sql( $b, da_entry( $kind ), 'alice', uuid(), da_rev( $kind, $id ), $id ) );
      assert_true( da_wait_lock_count( 2 ) >= 2, "$kind: the constituent delete waits too" );
      $f->query( 'ROLLBACK' );
      $ra = tl_reap( $a )[0]['outcome'];
      $rb = tl_reap( $b )[0]['outcome'];
      $f->close();
      assert_eq( 'DELETED', $ra, "$kind: the solution delete completes" );
      assert_eq( 'DELETED', $rb, "$kind: the constituent delete runs after it and finds the record free" );
    }
  } );
}

// A deadlock that still happens (another session takes a lock out of order) rolls the delete back and is reported as TRANSACTION_LOST
function test_da_a_delete_chosen_as_a_deadlock_victim_reports_transaction_lost()
{
  da_boot();
  da_without_claim_trigger( function () {
    da_seed();
    $f = da_connect( 'fixture' );
    $f->query( 'DELETE FROM solutionBuffer WHERE solutionID = 2' );
    $f->query( 'DELETE FROM solutionAnalyte WHERE solutionID = 2' );
    $f->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 2, 1 )' );
    // The other session is the heavier transaction, so the delete is the one InnoDB rolls back
    $f->query( 'START TRANSACTION' );
    $f->query( 'UPDATE spectrum SET molarCoefficient = molarCoefficient + 1' );
    $f->query( "UPDATE extinctionProfile SET xml = CONCAT( xml, ' ' )" );
    $f->query( 'UPDATE bufferLink SET concentration = concentration + 1' );
    $f->query( 'SELECT COUNT(*) FROM solutionPerson WHERE solutionID = 2 FOR UPDATE' );
    $a = da_connect();
    tl_async( $a, da_sql( $a, 'delete_solution_atomic', 'alice', uuid(), da_rev( 'solution', 2 ), 2 ) );
    assert_true( da_wait_lock() >= 1, 'the delete waits for the owner row' );
    $f->query( 'SELECT COUNT(*) FROM buffer WHERE bufferID = 1 FOR UPDATE' );
    $row = tl_reap( $a )[0];
    $f->query( 'ROLLBACK' );
    $f->close();
    assert_eq( 'TRANSACTION_LOST', $row['outcome'], 'the delete reports its transaction lost' );
    assert_eq( 1, da_count( 'SELECT COUNT(*) FROM solution WHERE solutionID = 2' ), 'nothing was deleted' );
  } );
}

// Joined transaction

function test_da_inside_a_callers_transaction_the_delete_joins_it()
{
  da_seed();
  $db = da_connect();
  $db->query( 'START TRANSACTION' );
  $key    = uuid();
  $before = da_state();
  assert_eq( 'DELETED', da_delete( $db, 'buffer', 'alice', $key, da_rev( 'buffer', 1 ), 1 )['outcome'], 'deleted inside the transaction' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  assert_eq( $before, da_state(), 'nothing is visible before the caller commits' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, da_state(), 'a rollback by the caller restores everything, including the key' );
  assert_eq( 'DELETED', da_delete( $db, 'buffer', 'alice', $key, da_rev( 'buffer', 1 ), 1 )['outcome'], 'the key is free again' );

  da_seed();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'DELETED', da_delete( $db, 'analyte', 'alice', uuid(), da_rev( 'analyte', 2 ), 2 )['outcome'], 'first delete' );
  assert_eq( 'IN_USE', da_delete( $db, 'buffer', 'alice', uuid(), da_rev( 'buffer', 2 ), 2 )['outcome'], 'a refusal does not end the transaction' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'still open' );
  $db->query( 'COMMIT' );
  assert_eq( 0, da_count( 'SELECT COUNT(*) FROM analyte WHERE analyteID = 2' ), 'the earlier delete is kept on commit' );
}

function test_da_a_failure_inside_a_callers_transaction_undoes_only_that_delete()
{
  da_seed();
  $db = da_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'DELETED', da_delete( $db, 'analyte', 'alice', uuid(), da_rev( 'analyte', 2 ), 2 )['outcome'], 'first delete' );
  da_arm( 'bufferPerson', 1 );
  assert_eq( 'WRITE_FAILED', da_delete( $db, 'buffer', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 )['outcome'], 'second delete fails' );
  da_disarm();
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'COMMIT' );
  assert_eq( 2, da_count( 'SELECT COUNT(*) FROM bufferLink WHERE bufferID = 1' ), 'the failed delete left its buffer whole' );
  assert_eq( 0, da_count( 'SELECT COUNT(*) FROM analyte WHERE analyteID = 2' ), 'the first delete is kept' );
  assert_eq( 1, da_count( 'SELECT COUNT(*) FROM buffer WHERE bufferID = 1' ), 'the second is not applied' );
}
