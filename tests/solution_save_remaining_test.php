<?php
// S1a cases added after the first pass: another instance with the same IDs, the retention boundary,
// the solution delete proxy, ambiguous GUIDs and a missing constituent inside an import.
// Run with: php tests/run.php s1_ (helpers come from solution_save_test.php)

function s1_other_name()
{
  return s1_name() . '_other';
}

function s1_other_connect( $user, $pass )
{
  $db = new mysqli( cfg( 'host' ), $user, $pass, s1_other_name(), cfg( 'port' ) );
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// A second instance that reuses A's catalog GUIDs and IDs but has its own people and passwords
function s1_boot_other()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name = s1_other_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/s1_hooks.sql' );
  $ids  = s1_ids();
  $root = connect( 'root' );
  $root->select_db( $name );
  foreach ( array( array( 2, $ids['B1'] ? '00000000-0000-4000-8000-000000000002' : '', 'other-alice-pw' ),
                   array( 6, '00000000-0000-4000-8000-000000000006', 'six-pw' ) ) as $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated, userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[0]}, '{$p[1]}', 'p{$p[0]}', 'Test', 'p{$p[0]}@example.org', MD5( '{$p[2]}' ), 1, 2, 'NONE', 'p{$p[0]}' )" );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description, pH ) VALUES ( 1, '{$ids['B1']}', 'B1', 7 )" );
  $root->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 1, 6, 0 )' );
  $root->query( "INSERT INTO analyte ( analyteID, analyteGUID, description, vbar ) VALUES ( 1, '{$ids['A1']}', 'A1', 0.73 )" );
  $root->query( 'INSERT INTO analytePerson ( analyteID, personID ) VALUES ( 1, 6 )' );
  list( $u, $pw ) = s1_logins()['app'];
  foreach ( s1_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '$u'@'%'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . s1_logins()['reader'][0] . "'@'%'" );
  $root->close();
  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . s1_other_name() . '`' );
  } );
}

function s1_other_save( $db, $guid, $pw, $key, $revision, $body )
{
  $sets = multi( $db, 'CALL save_solution(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return s1_literal( $db, $v ); },
                 array( $guid, $pw, 1, $key, $revision, s1_json( $body ) ) ) ) . ')' );
  return $sets[0][0];
}

// ---------------------------------------------------------------------------------------------
// T17: the same IDs in another instance confer nothing
// ---------------------------------------------------------------------------------------------

function test_s1_t17_ids_and_credentials_from_another_instance_are_refused()
{
  s1_seed();
  s1_boot_other();
  $ids  = s1_ids();
  $six  = '00000000-0000-4000-8000-000000000006';
  $a    = s1_connect();
  list( $u, $pw ) = s1_logins()['app'];
  $b    = s1_other_connect( $u, $pw );
  $key  = uuid();
  $gb   = uuid();
  $body = s1_body( 'create', $gb, 6, array( 'description' => 'in B', 'common_vbar20' => 0.7, 'storage_temp' => 4, 'notes' => 'b' ),
                   array( 'buffer_guid' => $ids['B1'], 'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '1' ) ) ) );
  $rb = s1_other_save( $b, $six, 'six-pw', $key, null, $body );
  assert_eq( 'SAVED', $rb['outcome'], 'person 6 saves in the other instance' );

  $stateA = s1_state();
  $readerB = s1_other_connect( s1_logins()['reader'][0], s1_logins()['reader'][1] );
  $stateB  = s1_state( $readerB );
  $revA    = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];

  // The other instance's solution is not addressable here
  assert_eq( 'NOT_FOUND', s1_save( $a, 'alice', uuid(), $revA, s1_body( 'edit', $gb, 2, array( 'notes' => 'x' ), array() ) )['outcome'], 'its solution GUID' );
  // Its person and password do not sign in here
  $p = multi( $a, 'CALL save_solution(' . implode( ', ', array_map( function ( $v ) use ( $a ) { return s1_literal( $a, $v ); },
              array( $six, 'six-pw', 1, uuid(), null, s1_json( s1_create_body( uuid(), array( 'owner_id' => 6 ) ) ) ) ) ) . ')' );
  assert_eq( 'NOT_PERMITTED', $p[0][0]['outcome'], 'its person' );
  // A person ID that exists only there cannot own a solution here
  $o = s1_save( $a, 'alice', uuid(), null, s1_create_body( uuid(), array( 'owner_id' => 6 ) ) );
  assert_eq( 'NOT_PERMITTED', $o['outcome'], 'its owner ID' );
  // Alice's credentials here do not work there
  $x = s1_other_save( $b, '00000000-0000-4000-8000-000000000002', 'analyst-pw', uuid(), null, s1_create_body( uuid(), array( 'owner_id' => 2 ) ) );
  assert_eq( 'NOT_PERMITTED', $x['outcome'], 'credentials here, used there' );
  assert_eq( $stateA, s1_state(), 'this instance unchanged' );
  assert_eq( $stateB, s1_state( $readerB ), 'the other instance unchanged' );

  // A request key used there is not a replay here
  $mine = s1_save( $a, 'alice', $key, null, s1_create_body( uuid() ) );
  assert_eq( 'SAVED', $mine['outcome'], 'the same key is a new request in this instance' );
  assert_eq( 1, (int) q1( $readerB, 'SELECT COUNT(*) FROM operationRecord' ), 'the other instance still holds only its own record' );
}

// ---------------------------------------------------------------------------------------------
// Retention boundary of operationRecord: no age limit in SQL; a purged record never duplicates
// ---------------------------------------------------------------------------------------------

function test_s1_retention_an_old_record_still_replays_and_a_purged_one_cannot_duplicate()
{
  s1_seed();
  $db    = s1_connect();
  $f     = s1_connect( 'fixture' );
  $ckey  = uuid();
  $ekey  = uuid();
  $guid  = uuid();
  $body  = s1_create_body( $guid );
  $c     = s1_save( $db, 'alice', $ckey, null, $body );
  $ebody = s1_edit_body( $guid, array( 'notes' => 'later' ), array() );
  $e     = s1_save( $db, 'alice', $ekey, $c['revision'], $ebody );
  assert_eq( array( 'SAVED', 'SAVED' ), array( $c['outcome'], $e['outcome'] ), 'create and edit' );

  // Ten years old: still inside the retry window, replays the original receipt
  $f->query( "UPDATE operationRecord SET createdAt = DATE_SUB( NOW(), INTERVAL 10 YEAR )" );
  $state = s1_state();
  $r = s1_save( $db, 'alice', $ckey, null, $body );
  assert_eq( array( 'REPLAYED', $c['solution_id'], $c['revision'] ), array( $r['outcome'], $r['solution_id'], $r['revision'] ), 'old create replays' );
  $r = s1_save( $db, 'alice', $ekey, $c['revision'], $ebody );
  assert_eq( array( 'REPLAYED', $e['revision'] ), array( $r['outcome'], $r['revision'] ), 'old edit replays' );
  assert_eq( $state, s1_state(), 'replays write nothing' );

  // Past retention (records purged): the same retries are refused, never applied twice
  $f->query( 'DELETE FROM operationRecord' );
  $state = s1_state();
  assert_eq( 'DUPLICATE_GUID', s1_save( $db, 'alice', $ckey, null, $body )['outcome'], 'create after purge: no second solution' );
  assert_eq( 'STALE_REVISION', s1_save( $db, 'alice', $ekey, $c['revision'], $ebody )['outcome'], 'edit after purge: stale, not reapplied' );
  assert_eq( $state, s1_state(), 'nothing written after the purge' );
  assert_eq( 3, s1_count( 'SELECT COUNT(*) FROM solution' ), 'one new solution only' );
}

// ---------------------------------------------------------------------------------------------
// T19: solution delete. S1a has no delete entry; the legacy procedure is checked as a proxy
// ---------------------------------------------------------------------------------------------

function test_s1_t19_legacy_solution_delete_removes_links_and_keeps_constituents()
{
  s1_seed();
  $legacy = s1_connect( 'legacy' );
  $before = s1_state();
  assert_eq( 0, s1_status( s1_call( $legacy, 'delete_solution', 'alice', array( 1 ) ) ), 'delete_solution' );
  $after = s1_state();
  foreach ( array( 'solution', 'solutionBuffer', 'solutionPerson', 'solutionAnalyte' ) as $t )
    assert_eq( array_values( array_filter( $before[ $t ], function ( $r ) { return (int) $r['solutionID'] !== 1; } ) ), $after[ $t ], "$t: only solution 1 removed" );
  foreach ( array( 'buffer', 'bufferPerson', 'analyte', 'analytePerson' ) as $t )
    assert_eq( $before[ $t ], $after[ $t ], "$t intact" );
}

// ---------------------------------------------------------------------------------------------
// Ambiguous GUIDs and a missing constituent inside an import
// ---------------------------------------------------------------------------------------------

function test_s1_guid_case_does_not_make_a_second_identity()
{
  s1_seed();
  $db    = s1_connect();
  $lower = uuid();
  $upper = strtoupper( $lower );
  $c     = s1_save( $db, 'alice', uuid(), null, s1_create_body( $upper ) );
  assert_eq( 'SAVED', $c['outcome'], 'create with an upper-case GUID' );
  $state = s1_state();
  assert_eq( 'DUPLICATE_GUID', s1_save( $db, 'alice', uuid(), null, s1_create_body( $lower ) )['outcome'], 'the lower-case spelling is the same identity' );
  assert_eq( $state, s1_state(), 'no second solution' );
  assert_eq( 'SAVED', s1_save( $db, 'alice', uuid(), $c['revision'], s1_edit_body( $lower, array( 'notes' => 'e' ), array() ) )['outcome'], 'edit by the other spelling' );
  assert_eq( 3, s1_count( 'SELECT COUNT(*) FROM solution' ), 'still one new solution' );
}

function test_s1_a_missing_constituent_in_an_import_leaves_the_outer_transaction_usable()
{
  s1_seed();
  $db     = s1_connect();
  $ids    = s1_ids();
  $before = s1_state();
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, s1_status( s1_call( $db, 'delete_analyte', 'alice', array( 5 ) ) ), 'earlier write in the outer transaction' );
  $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid(), array( 'constituents' => (object) array( 'buffer_guid' => $ids['B1'],
           'upsert' => array( array( 'analyte_guid' => uuid(), 'amount' => '1' ) ) ) ) ), 1, 'save_solution_in_import' );
  assert_eq( 'CONSTITUENT_NOT_FOUND', $row['outcome'], 'missing analyte refused' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the outer transaction is still open' );
  $ok = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), 1, 'save_solution_in_import' );
  assert_eq( 'SAVED', $ok['outcome'], 'the caller can continue and save in the same transaction' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, s1_state(), 'the outer rollback removes everything' );
}
