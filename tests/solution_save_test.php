<?php
// S1a: atomic solution save (save_solution, save_solution_in_import, solution_save_capabilities).
// Run with: php tests/run.php s1_
//
// Each case follows the S1 test plan (T1 to T19). The tests use their own database, loaded from this
// checkout plus tests/fixtures/s1_hooks.sql (observation and failure injection, test only), and three
// logins: the application account (EXECUTE on the S1 allowlist only), an independent reader (SELECT
// only) and a fixture account. Every assertion on durable state reads through the reader.

function s1_name()
{
  return cfg( 'db' ) . '_s1';
}

function s1_logins()
{
  return array( 'app'     => array( 'us3t_s1_app',     's1-app-pw' ),
                'reader'  => array( 'us3t_s1_reader',  's1-reader-pw' ),
                'fixture' => array( 'us3t_s1_fixture', 's1-fixture-pw' ),
                // the shipped desktop principal: database-wide DML and EXECUTE (probe only)
                'legacy'  => array( 'us3t_s1_legacy',  's1-legacy-pw' ) );
}

// The canonical S1 application allowlist: the save entries, the constituent deletes, the
// sign-in routines and the eleven procedures of the desktop import sequence.
function s1_allowlist()
{
  return array( 'validate_user', 'get_user_info', 'solution_save_capabilities', 'save_solution',
                'save_solution_in_import', 'delete_buffer', 'delete_analyte', 'get_solution_revision',
                'get_experiment_info_by_runID', 'new_experiment', 'get_experiment_info', 'delete_speedsteps',
                'delete_rawData', 'delete_experiment_solutions', 'delete_cell_experiments', 'new_cell_experiment',
                'new_rawData', 'upload_aucData', 'new_experiment_solution' );
}

function s1_connect( $who = 'app' )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), s1_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = s1_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, s1_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, name
function s1_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
  );
}

function s1_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = s1_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/s1_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  foreach ( s1_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
  foreach ( s1_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . s1_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . s1_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . s1_logins()['legacy'][0] . "'@'%'" );
  foreach ( s1_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . s1_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . s1_name() . '`' );
    foreach ( s1_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

// Known catalog rows. Alice owns B1, B2, A1 to A3, A5, A6; Carol owns B3 (private) and A4.
function s1_ids()
{
  return array(
    'B1' => '00000000-0000-4000-8000-0000000b0001', 'B2' => '00000000-0000-4000-8000-0000000b0002',
    'B3' => '00000000-0000-4000-8000-0000000b0003',
    'A1' => '00000000-0000-4000-8000-0000000a0001', 'A2' => '00000000-0000-4000-8000-0000000a0002',
    'A3' => '00000000-0000-4000-8000-0000000a0003', 'A4' => '00000000-0000-4000-8000-0000000a0004',
    'A5' => '00000000-0000-4000-8000-0000000a0005', 'A6' => '00000000-0000-4000-8000-0000000a0006',
    'S1' => '00000000-0000-4000-8000-0000000e0001', 'S2' => '00000000-0000-4000-8000-0000000e0002',
  );
}

// Resets data to the seed: two solutions S-1 and S-2 that share analyte A1 and buffer B1, S-1 holding the
// amount 0.12345679 that six-digit formatting cannot round-trip.
function s1_seed()
{
  s1_boot();
  $f   = s1_connect( 'fixture' );
  $ids = s1_ids();
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'solutionAnalyte', 'solutionBuffer', 'solutionPerson', 'solution', 'bufferPerson', 'buffer',
                   'analytePerson', 'analyte', 'operationRecord', 'extinctionProfile', 'experimentSolutionChannel',
                   'experiment', 's1_obs', 's1_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->query( "DELETE FROM people WHERE personID = 6" );

  foreach ( array( 'B1' => array( 1, 2, 0 ), 'B2' => array( 2, 2, 0 ), 'B3' => array( 3, 3, 1 ) ) as $k => $b )
  {
    $f->query( "INSERT INTO buffer ( bufferID, bufferGUID, description, pH ) VALUES ( {$b[0]}, '{$ids[$k]}', '$k', 7.0 )" );
    $f->query( "INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( {$b[0]}, {$b[1]}, {$b[2]} )" );
  }
  foreach ( array( 'A1' => 2, 'A2' => 2, 'A3' => 2, 'A4' => 3, 'A5' => 2, 'A6' => 2 ) as $k => $owner )
  {
    $id = (int) substr( $k, 1 );
    $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, description, vbar ) VALUES ( $id, '{$ids[$k]}', '$k', 0.73 )" );
    $f->query( "INSERT INTO analytePerson ( analyteID, personID ) VALUES ( $id, $owner )" );
  }
  foreach ( array( 'S1' => 1, 'S2' => 2 ) as $k => $id )
  {
    $f->query( "INSERT INTO solution ( solutionID, solutionGUID, description, commonVbar20, storageTemp, notes )
                VALUES ( $id, '{$ids[$k]}', 'S-$id', 0.73, 4, 'seed' )" );
    $f->query( "INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( $id, 2 )" );
    $f->query( "INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( $id, 1 )" );
  }
  $f->query( "INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 1, 1, 0.12345679 ), ( 1, 2, 0.5 ), ( 2, 1, 0.25 )" );
  $f->close();
}

function s1_literal( $db, $v )
{
  return sql_literal( $db, $v );
}

// CALL a procedure as a person, returning every result set
function s1_call( $db, $proc, $who, $args = array() )
{
  $p   = s1_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return s1_literal( $db, $v ); }, $all ) ) . ')' );
}

// save_solution (or the import entry) and return its one result row
function s1_save( $db, $who, $key, $revision, $payload, $version = 1, $entry = 'save_solution' )
{
  $sets = s1_call( $db, $entry, $who, array( $version, $key, $revision, is_array( $payload ) ? s1_json( $payload ) : $payload ) );
  assert_eq( 1, count( $sets ), "$entry returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$entry returns one row" );
  return $sets[0][0];
}

function s1_json( $payload )
{
  return json_encode( $payload, JSON_UNESCAPED_SLASHES );
}

// A payload array. $fields and $cons are PHP arrays; empty ones encode as objects.
function s1_body( $intent, $guid, $owner, $fields, $cons )
{
  return array( 'intent' => $intent, 'solution_guid' => $guid, 'owner_id' => $owner,
                'fields' => (object) $fields, 'constituents' => (object) $cons );
}

function s1_create_body( $guid = null, $over = array() )
{
  $ids  = s1_ids();
  $body = s1_body( 'create', $guid ?: uuid(), 2,
                   array( 'description' => 'S-new', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' ),
                   array( 'buffer_guid' => $ids['B1'],
                          'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '0.5' ),
                                             array( 'analyte_guid' => $ids['A2'], 'amount' => '0.25' ) ) ) );
  foreach ( $over as $k => $v )
    $body[ $k ] = $v;
  return $body;
}

function s1_edit_body( $guid, $fields, $cons )
{
  return s1_body( 'edit', $guid, 2, $fields, $cons );
}

// The durable state the independent reader sees: every table the save touches or must preserve.
function s1_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: s1_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'solution'        => 'SELECT * FROM solution ORDER BY solutionID',
    'solutionBuffer'  => 'SELECT * FROM solutionBuffer ORDER BY solutionID',
    'solutionAnalyte' => 'SELECT solutionAnalyte.*, amount + 0e0 AS amount_exact FROM solutionAnalyte ORDER BY solutionID, analyteID',
    'solutionPerson'  => 'SELECT * FROM solutionPerson ORDER BY solutionID',
    'buffer'          => 'SELECT * FROM buffer ORDER BY bufferID',
    'bufferPerson'    => 'SELECT * FROM bufferPerson ORDER BY bufferID',
    'analyte'         => 'SELECT * FROM analyte ORDER BY analyteID',
    'analytePerson'   => 'SELECT * FROM analytePerson ORDER BY analyteID',
    'operationRecord' => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

function s1_solution( $guid )
{
  $reader = s1_connect( 'reader' );
  $row    = q( $reader, "SELECT * FROM solution WHERE solutionGUID = '$guid'" );
  $id     = $row ? (int) $row[0]['solutionID'] : 0;
  $out    = array( 'solution' => $row ? $row[0] : null,
                   'owner'    => q( $reader, "SELECT personID FROM solutionPerson WHERE solutionID = $id" ),
                   'buffer'   => q( $reader, "SELECT bufferID FROM solutionBuffer WHERE solutionID = $id" ),
                   'analytes' => q( $reader, "SELECT analyteID, amount + 0e0 AS amount_exact, rowVersion FROM solutionAnalyte WHERE solutionID = $id ORDER BY analyteID" ) );
  $reader->close();
  return $out;
}

function s1_count( $sql )
{
  $reader = s1_connect( 'reader' );
  $n      = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

// The stored single-precision value of a decimal, read back as a double
function s1_float( $text )
{
  $reader = s1_connect( 'reader' );
  $v      = q1( $reader, "SELECT CAST( $text AS DECIMAL( 30, 20 ) ) + 0e0" );
  $reader->close();
  return $v;
}

function s1_obs( $where = '1' )
{
  $reader = s1_connect( 'reader' );
  $rows   = q( $reader, "SELECT * FROM s1_obs WHERE $where ORDER BY seq" );
  $reader->close();
  return $rows;
}

function s1_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = s1_connect( 'fixture' );
  $f->query( "INSERT INTO s1_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function s1_disarm()
{
  $f = s1_connect( 'fixture' );
  $f->query( 'TRUNCATE TABLE s1_fail' );
  $f->close();
}

// Runs a statement without waiting; s1_reap collects its first result row
function s1_async( $db, $sql )
{
  $db->query( $sql, MYSQLI_ASYNC );
}

function s1_reap( $db )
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

function s1_save_sql( $db, $who, $key, $revision, $body, $entry = 'save_solution' )
{
  $p = s1_people()[ $who ];
  return "CALL $entry(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return s1_literal( $db, $v ); },
                                                    array( $p[0], $p[1], 1, $key, $revision, is_array( $body ) ? s1_json( $body ) : $body ) ) ) . ')';
}

function s1_error_code( callable $fn )
{
  try
  {
    $fn();
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getCode();
  }
  return 0;
}

// ---------------------------------------------------------------------------------------------
// T2: standalone create with existing constituents
// ---------------------------------------------------------------------------------------------

function test_s1_t2_create_with_existing_constituents()
{
  s1_seed();
  $db     = s1_connect();
  $before = s1_state();
  $guid   = uuid();
  $key    = uuid();
  $row    = s1_save( $db, 'alice', $key, null, s1_create_body( $guid ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( $guid, $row['solution_guid'], 'identity' );

  $s = s1_solution( $guid );
  assert_eq( (int) $row['solution_id'], (int) $s['solution']['solutionID'], 'returned ID' );
  assert_eq( 'S-new', $s['solution']['description'], 'description' );
  assert_eq( 0.73, (float) $s['solution']['commonVbar20'], 'vbar' );
  assert_eq( 4, (float) $s['solution']['storageTemp'], 'storage temp' );
  assert_eq( 'n', $s['solution']['notes'], 'notes' );
  assert_eq( array( array( 'personID' => 2 ) ), $s['owner'], 'owner link' );
  assert_eq( array( array( 'bufferID' => 1 ) ), $s['buffer'], 'buffer link' );
  assert_eq( array( 1, 2 ), array_map( function ( $a ) { return (int) $a['analyteID']; }, $s['analytes'] ), 'analyte rows' );
  assert_eq( array( s1_float( '0.5' ), s1_float( '0.25' ) ),
             array_map( function ( $a ) { return (float) $a['amount_exact']; }, $s['analytes'] ), 'stored amounts' );
  assert_true( (int) $s['solution']['rowVersion'] > 0, 'revision set' );
  assert_eq( (int) $s['solution']['rowVersion'], (int) $row['revision'], 'returned revision is the root revision' );

  $rec = q( s1_connect( 'reader' ), 'SELECT * FROM operationRecord' );
  assert_eq( 1, count( $rec ), 'one operation record' );
  assert_eq( $key, $rec[0]['operationID'], 'record key' );
  assert_eq( 'solution.save', $rec[0]['kind'], 'record kind' );
  assert_eq( 2, (int) $rec[0]['actingPersonID'], 'record actor' );

  // No side effects: catalog rows and the other solutions are as seeded
  $after = s1_state();
  foreach ( array( 'buffer', 'bufferPerson', 'analyte', 'analytePerson' ) as $t )
    assert_eq( $before[ $t ], $after[ $t ], "$t unchanged" );
  assert_eq( $before['solution'], array_slice( $after['solution'], 0, 2 ), 'seed solutions unchanged' );
  assert_eq( 3, count( $after['solutionAnalyte'] ) - 2, 'seed analyte rows plus two new ones' );
}

// ---------------------------------------------------------------------------------------------
// T3: edit, replace one analyte
// ---------------------------------------------------------------------------------------------

function test_s1_t3_edit_replaces_one_analyte()
{
  s1_seed();
  $db   = s1_connect();
  $ids  = s1_ids();
  $guid = uuid();
  $new  = s1_save( $db, 'alice', uuid(), null, s1_create_body( $guid ) );
  assert_eq( 'SAVED', $new['outcome'] );
  $sid  = (int) $new['solution_id'];

  $reader = s1_connect( 'reader' );
  $keep   = q( $reader, "SELECT *, amount + 0e0 AS e FROM solutionAnalyte WHERE solutionID = $sid AND analyteID = 2" );
  $cat    = s1_state();
  $f      = s1_connect( 'fixture' );
  $f->query( 'TRUNCATE TABLE s1_obs' );
  $row    = s1_save( $db, 'alice', uuid(), $new['revision'],
                     s1_edit_body( $guid, array(), array( 'remove' => array( $ids['A1'] ),
                                                            'upsert' => array( array( 'analyte_guid' => $ids['A3'], 'amount' => '1.5' ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'edit outcome' );
  assert_eq( $sid, (int) $row['solution_id'], 'same identity' );

  $reader->query( 'COMMIT' );
  assert_eq( $keep, q( $reader, "SELECT *, amount + 0e0 AS e FROM solutionAnalyte WHERE solutionID = $sid AND analyteID = 2" ), 'sibling row unchanged byte for byte' );
  assert_eq( array( 2, 3 ), array_map( 'intval', array_column( q( $reader, "SELECT analyteID FROM solutionAnalyte WHERE solutionID = $sid ORDER BY 1" ), 'analyteID' ) ), 'A1 replaced by A3' );
  assert_eq( s1_float( '1.5' ), (float) q1( $reader, "SELECT amount + 0e0 FROM solutionAnalyte WHERE solutionID = $sid AND analyteID = 3" ), 'new amount' );
  assert_true( (int) $row['revision'] > (int) $new['revision'], 'revision advanced' );
  assert_eq( (int) $row['revision'], (int) q1( $reader, "SELECT rowVersion FROM solution WHERE solutionID = $sid" ), 'returned revision is stored' );
  $after = s1_state();
  foreach ( array( 'buffer', 'bufferPerson', 'analyte', 'analytePerson' ) as $t )
    assert_eq( $cat[ $t ], $after[ $t ], "catalog $t untouched" );
  assert_eq( 1, count( s1_obs( "tbl = 'solution'" ) ), 'root written once by the edit' );
}

// ---------------------------------------------------------------------------------------------
// T4: unrelated edit keeps the seeded amount and rewrites no analyte row
// ---------------------------------------------------------------------------------------------

function test_s1_t4_notes_only_edit_leaves_amounts_alone()
{
  s1_seed();
  $db     = s1_connect();
  $reader = s1_connect( 'reader' );
  $before = q( $reader, 'SELECT *, amount + 0e0 AS e FROM solutionAnalyte WHERE solutionID = 1 ORDER BY analyteID' );
  $rev    = (int) q1( $reader, 'SELECT rowVersion FROM solution WHERE solutionID = 1' );
  $seeded = (float) $before[0]['e'];
  assert_eq( 0.12345679104328156, $seeded, 'the seeded amount is a FLOAT that six digits cannot round-trip' );
  s1_disarm();
  $f = s1_connect( 'fixture' );
  $f->query( 'TRUNCATE TABLE s1_obs' );

  $row = s1_save( $db, 'alice', uuid(), $rev, s1_edit_body( s1_ids()['S1'], array( 'notes' => 'changed' ), array() ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $reader->query( 'COMMIT' );
  assert_eq( $before, q( $reader, 'SELECT *, amount + 0e0 AS e FROM solutionAnalyte WHERE solutionID = 1 ORDER BY analyteID' ), 'analyte rows unchanged' );
  assert_eq( 0, count( s1_obs( "tbl = 'solutionAnalyte'" ) ), 'no write to solutionAnalyte in the observation log' );
  assert_eq( 'changed', q1( $reader, 'SELECT notes FROM solution WHERE solutionID = 1' ), 'notes changed' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );

  // Setting an amount to the value it already has writes nothing either
  $row2 = s1_save( $db, 'alice', uuid(), $row['revision'],
                   s1_edit_body( s1_ids()['S1'], array(), array( 'upsert' => array( array( 'analyte_guid' => s1_ids()['A2'], 'amount' => '0.5' ) ) ) ) );
  assert_eq( 'SAVED', $row2['outcome'], 'same-amount upsert outcome' );
  assert_eq( 0, count( s1_obs( "tbl = 'solutionAnalyte'" ) ), 'an unchanged amount is not rewritten' );
}

// ---------------------------------------------------------------------------------------------
// T1: the incumbent desktop call sequence, as the compatibility oracle
// ---------------------------------------------------------------------------------------------

function s1_legacy_save( $db, $solGuid, $amounts )
{
  $a = s1_people()['alice'];
  $c = function ( $proc, $args ) use ( $db, $a ) {
    $all = array_merge( array( $a[0], $a[1] ), $args );
    $sets = multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
    return (int) $sets[0][0]['status'];
  };
  assert_eq( 0, $c( 'new_solution', array( $solGuid, 'T1 legacy', 0.73, 4, '', 0, 0, 2 ) ), 'new_solution' );
  $sid = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  assert_eq( 0, $c( 'new_solutionBuffer', array( $sid, 1, '' ) ), 'new_solutionBuffer' );
  assert_eq( 0, $c( 'delete_solutionAnalytes', array( $sid ) ), 'delete_solutionAnalytes' );
  foreach ( $amounts as $analyteID => $amount )
    assert_eq( 0, $c( 'new_solutionAnalyte', array( $sid, $analyteID, '', $amount ) ), 'new_solutionAnalyte' );
  return $sid;
}

function test_s1_t1_legacy_sequence_is_the_oracle_for_stored_amounts()
{
  s1_seed();
  $legacy = s1_connect( 'legacy' );
  $amounts = array( 1 => '0.123457', 2 => '0.1234567891', 3 => '0.99999949' );
  $guid   = uuid();
  $sid    = s1_legacy_save( $legacy, $guid, $amounts );
  $old    = s1_solution( $guid );
  assert_eq( 1, count( $old['owner'] ), 'legacy owner link' );
  assert_eq( 1, (int) $old['buffer'][0]['bufferID'], 'legacy buffer link' );
  assert_eq( 3, count( $old['analytes'] ), 'legacy analyte rows' );
  echo '     (T1 oracle: root revision ' . $old['solution']['rowVersion'] . ', stored ' .
       implode( ', ', array_column( $old['analytes'], 'amount_exact' ) ) . ")\n";

  // The same amounts through save_solution are stored as the identical FLOATs
  $db   = s1_connect();
  $new  = uuid();
  $row  = s1_save( $db, 'alice', uuid(), null, s1_create_body( $new, array( 'constituents' => (object) array(
    'buffer_guid' => s1_ids()['B1'],
    'upsert' => array( array( 'analyte_guid' => s1_ids()['A1'], 'amount' => '0.123457' ),
                       array( 'analyte_guid' => s1_ids()['A2'], 'amount' => '0.1234567891' ),
                       array( 'analyte_guid' => s1_ids()['A3'], 'amount' => '0.99999949' ) ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'save outcome' );
  $s = s1_solution( $new );
  assert_eq( array_column( $old['analytes'], 'amount_exact' ), array_column( $s['analytes'], 'amount_exact' ), 'stored FLOATs equal the legacy path' );
}

// ---------------------------------------------------------------------------------------------
// T5: failure at every write boundary leaves the previous aggregate
// ---------------------------------------------------------------------------------------------

function s1_failure_points_create()
{
  return array( array( 'operationRecord', 1 ), array( 'solution', 1 ), array( 'solutionPerson', 1 ), array( 'solutionBuffer', 1 ),
                array( 'solutionAnalyte', 1 ), array( 'solutionAnalyte', 2 ), array( 'solution', 2 ), array( 'operationRecord', 2 ) );
}

function s1_failure_points_replace()
{
  return array( array( 'operationRecord', 1 ), array( 'solutionBuffer', 1 ), array( 'solutionAnalyte', 1 ), array( 'solutionAnalyte', 2 ),
                array( 'solutionAnalyte', 3 ), array( 'solution', 1 ), array( 'operationRecord', 2 ) );
}

function test_s1_t5_failure_after_root_each_link_and_replacement()
{
  $ids = s1_ids();
  foreach ( array( 'create', 'replace' ) as $mode )
    foreach ( $mode === 'create' ? s1_failure_points_create() : s1_failure_points_replace() as $pt )
    {
      list( $tbl, $n ) = $pt;
      s1_seed();
      $db   = s1_connect();
      $rev  = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];
      $body = $mode === 'create' ? s1_create_body( uuid() )
            : s1_edit_body( $ids['S1'], array( 'description' => 'replaced' ),
                            array( 'buffer_guid' => $ids['B2'],
                                   'remove' => array( $ids['A2'] ),
                                   'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '2.5' ),
                                                      array( 'analyte_guid' => $ids['A3'], 'amount' => '1.5' ) ) ) );
      $before = s1_state();
      s1_arm( $tbl, $n );
      $row = s1_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$mode failing write $n on $tbl: outcome" );
      assert_eq( null, $row['solution_id'], "$mode $tbl#$n no identity" );
      assert_eq( $before, s1_state(), "$mode $tbl#$n: the complete previous aggregate, no revision, no operation record" );
      $hit = array_filter( s1_obs( "tbl = '$tbl'" ), function ( $o ) { return true; } );
      assert_true( count( $hit ) >= $n, "$mode $tbl#$n: the observation log shows the writes that happened ($n or more)" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$mode $tbl#$n: no transaction left open" );
      // The same request then succeeds once the fault is gone
      s1_disarm();
      $ok = s1_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body );
      assert_eq( 'SAVED', $ok['outcome'], "$mode $tbl#$n: a clean retry saves" );
    }
}

function test_s1_t5_an_observer_sees_only_complete_states_during_the_save()
{
  s1_seed();
  $db   = s1_connect();
  $obs  = s1_connect( 'reader' );
  $guid = uuid();
  $before = s1_state();
  s1_arm( 'solutionAnalyte', 1, 'sleep', 3 );
  s1_async( $db, s1_save_sql( $db, 'alice', uuid(), null, s1_create_body( $guid ) ) );

  // The observation table is MyISAM and locked by the open statement, so wait on the sleeping session instead
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    usleep( 100000 );
    $root   = s1_connect( 'root' );
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep' AND db = '" . s1_name() . "'" );
    $root->close();
  }
  assert_true( $asleep >= 1, 'the save is asleep inside its first analyte write' );
  assert_eq( $before, s1_state( $obs ), 'during the open transaction the observer sees the previous state only' );
  $rows = s1_reap( $db );
  assert_eq( 'SAVED', $rows[0]['outcome'], 'save finishes' );
  s1_disarm();
  $after = s1_solution( $guid );
  assert_eq( 2, count( $after['analytes'] ), 'the committed state is complete' );
}

// ---------------------------------------------------------------------------------------------
// T6, T7: retry and conflict
// ---------------------------------------------------------------------------------------------

function test_s1_t6_retry_with_the_same_key_commits_once()
{
  s1_seed();
  $db   = s1_connect();
  $key  = uuid();
  $body = s1_create_body( uuid() );
  $one  = s1_save( $db, 'alice', $key, null, $body );
  $mid  = s1_state();
  $two  = s1_save( $db, 'alice', $key, null, $body );
  assert_eq( 'SAVED', $one['outcome'] );
  assert_eq( 'REPLAYED', $two['outcome'], 'retry outcome' );
  assert_eq( array( $one['solution_id'], $one['solution_guid'], $one['revision'] ),
             array( $two['solution_id'], $two['solution_guid'], $two['revision'] ), 'original identity and revision' );
  assert_eq( $mid, s1_state(), 'no new rows, nothing rewritten' );
  assert_eq( 1, s1_count( 'SELECT COUNT(*) FROM operationRecord' ), 'one record' );

  // After a later edit the retry still returns the original revision
  $edit = s1_save( $db, 'alice', uuid(), $one['revision'], s1_edit_body( $body['solution_guid'], array( 'notes' => 'later' ), array() ) );
  $three = s1_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $three['outcome'], 'retry after a later edit' );
  assert_eq( $one['revision'], $three['revision'], 'original revision, not the current one' );
  assert_true( (int) $edit['revision'] > (int) $one['revision'], 'edit advanced' );
}

function test_s1_t6_a_retry_checks_present_authority_before_disclosing()
{
  s1_seed();
  $db   = s1_connect();
  $key  = uuid();
  $body = s1_create_body( uuid() );
  $one  = s1_save( $db, 'alice', $key, null, $body );

  // Another person with the same key learns nothing
  $other = s1_save( $db, 'carol', $key, null, $body );
  assert_eq( 'KEY_CONFLICT', $other['outcome'], 'another person' );
  assert_eq( null, $other['solution_id'], 'nothing disclosed to another person' );

  // Alice loses her link to the solution: the retry is refused and discloses nothing
  $f = s1_connect( 'fixture' );
  $f->query( "DELETE FROM solutionPerson WHERE solutionID = {$one['solution_id']}" );
  $f->query( "INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( {$one['solution_id']}, 3 )" );
  $gone = s1_save( $db, 'alice', $key, null, $body );
  assert_eq( 'NOT_PERMITTED', $gone['outcome'], 'authority lost' );
  assert_eq( null, $gone['revision'], 'no revision disclosed' );

  // A wrong password is refused before any replay
  $p   = s1_people()['alice'];
  $bad = multi( $db, "CALL save_solution('{$p[0]}', 'wrong', 1, '$key', NULL, " . s1_literal( $db, s1_json( $body ) ) . ')' );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credential' );
}

function test_s1_t7_same_key_with_changed_contents_conflicts()
{
  s1_seed();
  $db   = s1_connect();
  $ids  = s1_ids();
  $key  = uuid();
  $body = s1_create_body( uuid() );
  $one  = s1_save( $db, 'alice', $key, null, $body );
  $mid  = s1_state();

  $changed = $body;
  $changed['fields'] = (object) array( 'description' => 'other', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' );
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $key, null, $changed )['outcome'], 'changed field' );

  $target = $body;
  $target['solution_guid'] = uuid();
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $key, null, $target )['outcome'], 'changed target' );

  $amount = $body;
  $amount['constituents'] = (object) array( 'buffer_guid' => $ids['B1'], 'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '0.6' ),
                                                                                        array( 'analyte_guid' => $ids['A2'], 'amount' => '0.25' ) ) );
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $key, null, $amount )['outcome'], 'changed amount' );

  // A saved edit's key with another expected revision
  $ekey = uuid();
  $ebody = s1_edit_body( $body['solution_guid'], array( 'notes' => 'e' ), array() );
  $e = s1_save( $db, 'alice', $ekey, $one['revision'], $ebody );
  assert_eq( 'SAVED', $e['outcome'] );
  $after = s1_state();
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $ekey, $e['revision'], $ebody )['outcome'], 'changed expected revision' );
  assert_eq( $after, s1_state(), 'state unchanged by the conflicts' );
  assert_true( $mid !== $after, 'the edit changed state' );
}

// ---------------------------------------------------------------------------------------------
// T8, T9: races
// ---------------------------------------------------------------------------------------------

// The MyISAM observation tables take table locks for a whole statement, so a statement that waits on a
// row lock while it fires a trigger would hold them against the other session. The claim INSERT is
// such a statement, so this race runs without the operationRecord insert trigger.
function s1_without_claim_trigger( callable $fn )
{
  $root = s1_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS s1_ai_operationRecord' );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER s1_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL s1_hook( 'operationRecord', 'I' )" );
  }
}

function test_s1_t8_concurrent_identical_requests_commit_once()
{
  s1_without_claim_trigger( 's1_t8_rounds' );
}

function s1_t8_rounds()
{
  for ( $round = 0; $round < 5; $round++ )
  {
    s1_seed();
    $a    = s1_connect();
    $b    = s1_connect();
    $key  = uuid();
    $body = s1_create_body( uuid() );
    $sql  = s1_save_sql( $a, 'alice', $key, null, $body );
    s1_async( $a, $sql );
    s1_async( $b, $sql );
    $ra = s1_reap( $a )[0];
    $rb = s1_reap( $b )[0];
    $outcomes = array( $ra['outcome'], $rb['outcome'] );
    sort( $outcomes );
    assert_eq( array( 'REPLAYED', 'SAVED' ), $outcomes, "round $round outcomes" );
    assert_eq( array( $ra['solution_id'], $ra['solution_guid'], $ra['revision'] ),
               array( $rb['solution_id'], $rb['solution_guid'], $rb['revision'] ), "round $round same identity and revision" );
    assert_eq( 3, s1_count( 'SELECT COUNT(*) FROM solution' ), "round $round one new solution" );
    assert_eq( 1, s1_count( 'SELECT COUNT(*) FROM operationRecord' ), "round $round one record" );
    assert_eq( 2, s1_count( "SELECT COUNT(*) FROM solutionAnalyte WHERE solutionID = {$ra['solution_id']}" ), "round $round two analyte rows" );
  }
}

function test_s1_t9_racing_edits_from_one_revision_commit_one()
{
  for ( $round = 0; $round < 5; $round++ )
  {
    s1_seed();
    $setup = s1_connect();
    $guid  = uuid();
    $new   = s1_save( $setup, 'alice', uuid(), null, s1_create_body( $guid ) );
    $a     = s1_connect();
    $b     = s1_connect();
    $ids   = s1_ids();
    $ea    = s1_edit_body( $guid, array( 'notes' => 'from A' ), array( 'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '7' ) ) ) );
    $eb    = s1_edit_body( $guid, array( 'description' => 'from B' ), array( 'remove' => array( $ids['A2'] ) ) );
    s1_async( $a, s1_save_sql( $a, 'alice', uuid(), $new['revision'], $ea ) );
    s1_async( $b, s1_save_sql( $b, 'alice', uuid(), $new['revision'], $eb ) );
    $ra = s1_reap( $a )[0];
    $rb = s1_reap( $b )[0];
    $o  = array( $ra['outcome'], $rb['outcome'] );
    sort( $o );
    assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
    $s = s1_solution( $guid );
    if ( $ra['outcome'] === 'SAVED' )
    {
      assert_eq( 'from A', $s['solution']['notes'], 'winner A notes' );
      assert_eq( 'S-new', $s['solution']['description'], 'loser B description not applied' );
      assert_eq( array( 1, 2 ), array_map( 'intval', array_column( $s['analytes'], 'analyteID' ) ), 'loser B removal not applied' );
      assert_eq( s1_float( '7' ), (float) $s['analytes'][0]['amount_exact'], 'winner A amount' );
    }
    else
    {
      assert_eq( 'n', $s['solution']['notes'], 'loser A notes not applied' );
      assert_eq( 'from B', $s['solution']['description'], 'winner B description' );
      assert_eq( array( 1 ), array_map( 'intval', array_column( $s['analytes'], 'analyteID' ) ), 'winner B removal' );
      assert_eq( s1_float( '0.5' ), (float) $s['analytes'][0]['amount_exact'], 'loser A amount not applied' );
    }
    $win = $ra['outcome'] === 'SAVED' ? $ra : $rb;
    assert_eq( (int) $win['revision'], (int) $s['solution']['rowVersion'], 'winner revision is stored' );
  }
}

// ---------------------------------------------------------------------------------------------
// T10: the six legacy mutators
// ---------------------------------------------------------------------------------------------

function s1_legacy_calls()
{
  $ids = s1_ids();
  return array(
    'new_solution'            => array( uuid(), 'x', 0.7, 4, '', 0, 0, 2 ),
    'update_solution'         => array( 1, $ids['S1'], 'x', 0.7, 4, 'x' ),
    'delete_solution'         => array( 1 ),
    'new_solutionBuffer'      => array( 1, 2, '' ),
    'new_solutionAnalyte'     => array( 1, 3, '', 1.5 ),
    'delete_solutionAnalytes' => array( 1 ),
  );
}

function test_s1_t10_legacy_mutators_are_refused_for_the_application_account()
{
  s1_seed();
  $db     = s1_connect();
  $rev    = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];
  $before = s1_state();
  foreach ( s1_legacy_calls() as $proc => $args )
  {
    $code = s1_error_code( function () use ( $db, $proc, $args ) { s1_call( $db, $proc, 'alice', $args ); } );
    assert_eq( 1370, $code, "$proc is refused (routine permission denied)" );
  }
  // Insert, delete-only and same-count replacement are all refused
  assert_eq( $before, s1_state(), 'no changed rows' );
  // The refused calls leave the prior revision usable
  $row = s1_save( $db, 'alice', uuid(), $rev, s1_edit_body( s1_ids()['S1'], array( 'notes' => 'still current' ), array() ) );
  assert_eq( 'SAVED', $row['outcome'], 'an edit with the prior revision still applies' );
}

function test_s1_t10_legacy_grants_probe_records_the_unconverted_exposure()
{
  s1_seed();
  $legacy = s1_connect( 'legacy' );
  $rev0   = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];
  $codes  = array();
  foreach ( array( 'new_solutionAnalyte' => array( 1, 3, '', 1.5 ), 'delete_solutionAnalytes' => array( 1 ),
                   'new_solutionBuffer' => array( 1, 2, '' ) ) as $proc => $args )
    $codes[ $proc ] = (int) s1_call( $legacy, $proc, 'alice', $args )[0][0]['status'];
  $rev1 = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];
  echo '     (legacy-grant probe: child changes ' . ( $rev1 === $rev0 ? 'did NOT' : 'did' ) . " advance the solution revision; statuses " . json_encode( $codes ) . ")\n";
  assert_eq( array( 0, 0, 0 ), array_values( $codes ), 'the legacy account can still call the mutators (pre-cutover state)' );
}

// ---------------------------------------------------------------------------------------------
// T11: a shared constituent cannot be deleted
// ---------------------------------------------------------------------------------------------

function test_s1_t11_deleting_a_shared_constituent_is_refused()
{
  foreach ( array( 'alice', 'admin' ) as $who )
  {
    s1_seed();
    $db     = s1_connect();
    $before = s1_state();
    $a = s1_call( $db, 'delete_analyte', $who, array( 1 ) )[0][0]['status'];
    $b = s1_call( $db, 'delete_buffer', $who, array( 1 ) )[0][0]['status'];
    assert_eq( 517, (int) $a, "$who: ANALYTE_IN_USE" );
    assert_eq( 516, (int) $b, "$who: BUFFER_IN_USE" );
    assert_eq( $before, s1_state(), "$who: both solutions, both revisions and the catalog unchanged" );
  }
  // An unused constituent still deletes
  s1_seed();
  $db = s1_connect();
  assert_eq( 0, (int) s1_call( $db, 'delete_analyte', 'alice', array( 5 ) )[0][0]['status'], 'unused analyte deletes' );
  assert_eq( 0, s1_count( 'SELECT COUNT(*) FROM analyte WHERE analyteID = 5' ), 'and is gone' );
}

// ---------------------------------------------------------------------------------------------
// T12: the EXECUTE-only account
// ---------------------------------------------------------------------------------------------

// Hardware and a project for the desktop import sequence
function s1_seed_import()
{
  $f = s1_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'lab', 'instrument', 'rotor', 'rotorCalibration', 'channel', 'project', 'projectPerson', 'experiment',
                   'cell', 'rawData', 'experimentSolutionChannel' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( "INSERT INTO lab ( labID, labGUID, name, building, room ) VALUES ( 1, '00000000-0000-4000-8000-0000000001ab', 'S1Lab', 'B1', '101' )" );
  $f->query( "INSERT INTO instrument ( instrumentID, labID, name, serialNumber ) VALUES ( 1, 1, 'I1', 'SN1' )" );
  $f->query( "INSERT INTO rotor ( rotorID, abstractRotorID, labID, rotorGUID, name, serialNumber ) VALUES ( 1, 1, 1, '00000000-0000-4000-8000-0000000003ab', 'R1', 'RS1' )" );
  $f->query( "INSERT INTO rotorCalibration ( rotorCalibrationID, rotorID, rotorCalibrationGUID, label ) VALUES ( 1, 1, '00000000-0000-4000-8000-0000000004ab', 'cal1' )" );
  $f->query( "INSERT INTO channel ( channelID, channelGUID ) VALUES ( 1, '00000000-0000-4000-8000-0000000005a1' )" );
  $f->query( "INSERT INTO project ( projectID, projectGUID, description, status ) VALUES ( 1, '00000000-0000-4000-8000-0000000006ab', 'S1Project', 'submitted' )" );
  $f->query( "INSERT INTO projectPerson ( projectID, personID ) VALUES ( 1, 2 )" );
  $f->query( 'TRUNCATE TABLE permits' );
  $f->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 2, 1 )' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->close();
}

function s1_status( $sets )
{
  foreach ( $sets as $set )
    if ( isset( $set[0]['status'] ) )
      return (int) $set[0]['status'];
  return null;
}

function test_s1_t12_the_import_sequence_and_saves_work_under_the_execute_only_account()
{
  s1_seed();
  s1_seed_import();
  $db  = s1_connect();
  $run = 'RUN-T12';
  $s = s1_call( $db, 'get_experiment_info_by_runID', 'alice', array( $run, 2 ) );
  $s = s1_call( $db, 'new_experiment', 'alice', array( uuid(), 1, $run, 1, 1, 2, 1, 1, 'velocity', 'RA', '', 20, 'lbl', 'cmt', '', 2 ) );
  assert_eq( 0, s1_status( $s ), 'new_experiment' );
  $exp = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  assert_true( $exp > 0, 'experiment ID' );
  assert_eq( 0, s1_status( s1_call( $db, 'get_experiment_info', 'alice', array( $exp ) ) ) ?? 0, 'get_experiment_info' );
  foreach ( array( 'delete_speedsteps', 'delete_rawData', 'delete_experiment_solutions', 'delete_cell_experiments' ) as $proc )
    assert_eq( 0, s1_status( s1_call( $db, $proc, 'alice', array( $exp ) ) ), $proc );
  // The solution is saved by the new entry; the import then attaches it to a channel
  $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ) );
  assert_eq( 'SAVED', $row['outcome'], 'save under the allowlist account' );
  assert_eq( 0, s1_status( s1_call( $db, 'new_cell_experiment', 'alice', array( uuid(), '1', 0, 1, $exp ) ) ), 'new_cell_experiment' );
  assert_eq( 0, s1_status( s1_call( $db, 'new_rawData', 'alice', array( uuid(), 'lbl', 'RUN-T12.1.A.auc', 'cmt', $exp, (int) $row['solution_id'], 1 ) ) ), 'new_rawData' );
  $rd = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  assert_eq( 0, s1_status( s1_call( $db, 'upload_aucData', 'alice', array( $rd, 'abc', md5( 'abc' ) ) ) ), 'upload_aucData' );
  assert_eq( 0, s1_status( s1_call( $db, 'new_experiment_solution', 'alice', array( $exp, (int) $row['solution_id'], 1 ) ) ), 'new_experiment_solution' );
  assert_eq( 1, s1_count( "SELECT COUNT(*) FROM experimentSolutionChannel WHERE experimentID = $exp" ), 'the channel mapping was stored' );
}

function test_s1_t12_direct_writes_and_internal_entries_are_refused()
{
  s1_seed();
  $db   = s1_connect();
  $ids  = s1_ids();
  $before = s1_state();
  $deny = array(
    "INSERT INTO solution ( solutionGUID, description ) VALUES ( UUID(), 'x' )", "UPDATE solution SET description = 'x'", 'DELETE FROM solution',
    'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 9, 1 )', 'UPDATE solutionBuffer SET bufferID = 2', 'DELETE FROM solutionBuffer',
    'INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 1, 3, 1 )', 'UPDATE solutionAnalyte SET amount = 9', 'DELETE FROM solutionAnalyte',
    'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 9, 2 )', 'UPDATE solutionPerson SET personID = 3', 'DELETE FROM solutionPerson',
    'DELETE FROM analyte', 'DELETE FROM buffer', 'DELETE FROM analytePerson',
    "INSERT INTO operationRecord ( operationID, kind, roots, requestSHA256 ) VALUES ( UUID(), 'x', '[]', 'x' )", 'UPDATE operationRecord SET receipt = NULL',
    'SELECT * FROM solution',
  );
  foreach ( $deny as $sql )
    assert_eq( 1142, s1_error_code( function () use ( $db, $sql ) { $db->query( $sql ); } ), "refused: $sql" );

  $p = s1_people()['alice'];
  $internal = array(
    "CALL solution_save_core( 'standalone', '{$p[0]}', '{$p[1]}', 1, UUID(), NULL, '{}' )",
    'CALL config()',
    "SELECT verify_user( '{$p[0]}', '{$p[1]}' )",
    "SELECT check_user( '{$p[0]}', '{$p[1]}' )",
    "SELECT verify_solution_permission( '{$p[0]}', '{$p[1]}', 1 )",
    "SELECT verify_buffer_permission( '{$p[0]}', '{$p[1]}', 1 )",
    "SELECT verify_analyte_permission( '{$p[0]}', '{$p[1]}', 1 )",
    "SELECT verify_owner_permission( '{$p[0]}', '{$p[1]}', 2, NULL )",
    "CALL delete_buffer_components( '{$p[0]}', '{$p[1]}', 1 )",
  );
  foreach ( $internal as $sql )
    assert_eq( 1370, s1_error_code( function () use ( $db, $sql ) { multi( $db, $sql ); } ), "internal entry refused: $sql" );
  assert_eq( $before, s1_state(), 'nothing changed' );
  echo '     (allowlist: EXECUTE on ' . implode( ', ', s1_allowlist() ) . "; no table privileges)\n";
}

// ---------------------------------------------------------------------------------------------
// T13: attach against delete of the same constituent
// ---------------------------------------------------------------------------------------------

function s1_constituent_cases()
{
  return array(
    'buffer'  => array( 'delete' => 'delete_buffer', 'id' => 5, 'inUse' => 516,
                        'make' => function ( $f ) { $f->query( "INSERT INTO buffer ( bufferID, bufferGUID, description, pH ) VALUES ( 5, '00000000-0000-4000-8000-0000000b0005', 'B5', 7 )" );
                                                    $f->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 5, 2, 0 )' ); },
                        'body' => function () { return s1_create_body( uuid(), array( 'constituents' => (object) array( 'buffer_guid' => '00000000-0000-4000-8000-0000000b0005' ) ) ); },
                        'count' => 'SELECT COUNT(*) FROM buffer WHERE bufferID = 5', 'refs' => 'SELECT COUNT(*) FROM solutionBuffer WHERE bufferID = 5' ),
    'analyte' => array( 'delete' => 'delete_analyte', 'id' => 5, 'inUse' => 517,
                        'make' => function ( $f ) { },   // A5 is in the seed
                        'body' => function () { return s1_create_body( uuid(), array( 'constituents' => (object) array(
                                    'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => s1_ids()['A5'], 'amount' => '1' ) ) ) ) ); },
                        'count' => 'SELECT COUNT(*) FROM analyte WHERE analyteID = 5', 'refs' => 'SELECT COUNT(*) FROM solutionAnalyte WHERE analyteID = 5' ),
  );
}

function test_s1_t13_delete_wins_the_race_and_the_attach_is_refused()
{
  foreach ( s1_constituent_cases() as $kind => $c )
  {
    s1_seed();
    $f = s1_connect( 'fixture' );
    $c['make']( $f );
    $d = s1_connect();
    $s = s1_connect();
    // A coordinated session writes no lastLogin: otherwise the people row would serialize the two sessions
    // before they reach the constituent lock this test is about
    $d->query( 'SET @US3_COORDINATED = 1' );
    $d->query( 'START TRANSACTION' );
    assert_eq( 0, s1_status( s1_call( $d, $c['delete'], 'alice', array( $c['id'] ) ) ), "$kind: delete joins the open transaction" );
    $body = $c['body']();
    s1_async( $s, s1_save_sql( $s, 'alice', uuid(), null, $body ) );
    usleep( 1500000 );
    $ready = array( $s ); $err = array(); $rej = array( $s );
    assert_eq( 0, mysqli_poll( $ready, $err, $rej, 0, 0 ), "$kind: the attach is still waiting for the constituent lock" );
    $d->query( 'COMMIT' );
    $row = s1_reap( $s )[0];
    assert_eq( 'CONSTITUENT_NOT_FOUND', $row['outcome'], "$kind: the attach is refused" );
    assert_eq( 0, s1_count( $c['count'] ), "$kind: the delete committed" );
    assert_eq( 0, s1_count( $c['refs'] ), "$kind: no solution lost or holds a dangling constituent" );
    assert_eq( 0, s1_count( "SELECT COUNT(*) FROM solution WHERE solutionGUID = '{$body['solution_guid']}'" ), "$kind: no solution created" );
  }
}

function test_s1_t13_attach_wins_the_race_and_the_delete_is_refused()
{
  foreach ( s1_constituent_cases() as $kind => $c )
  {
    s1_seed();
    $f = s1_connect( 'fixture' );
    $c['make']( $f );
    $a = s1_connect();
    $d = s1_connect();
    $d->query( 'SET @US3_COORDINATED = 1' );   // see the other race: keep the people row out of it
    $body = $c['body']();
    $a->query( 'START TRANSACTION' );
    $row = s1_save( $a, 'alice', uuid(), null, $body, 1, 'save_solution_in_import' );
    assert_eq( 'SAVED', $row['outcome'], "$kind: the attach saves inside the open transaction" );
    s1_async( $d, 'CALL ' . $c['delete'] . "('" . s1_people()['alice'][0] . "', '" . s1_people()['alice'][1] . "', {$c['id']})" );
    usleep( 1500000 );
    $a->query( 'COMMIT' );
    $res = s1_reap( $d );
    assert_eq( $c['inUse'], (int) $res[0]['status'], "$kind: the delete is refused as in use" );
    assert_eq( 1, s1_count( $c['count'] ), "$kind: the constituent remains" );
    assert_eq( 1, s1_count( $c['refs'] ), "$kind: the solution keeps its constituent" );
  }
}

// ---------------------------------------------------------------------------------------------
// T14, T15: transaction mode and composition with an outer unit of work
// ---------------------------------------------------------------------------------------------

function test_s1_t14_the_standalone_entry_refuses_an_active_transaction()
{
  s1_seed();
  $db = s1_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, s1_status( s1_call( $db, 'delete_analyte', 'alice', array( 5 ) ) ), 'an earlier write in the caller\'s transaction' );
  $before = s1_state();
  $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ) );
  assert_eq( 'TRANSACTION_ACTIVE', $row['outcome'], 'standalone refused before any write' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction was not ended' );
  $db->query( 'ROLLBACK' );
  assert_eq( 1, s1_count( 'SELECT COUNT(*) FROM analyte WHERE analyteID = 5' ), 'the earlier write could still be rolled back' );
  assert_eq( $before['solution'], s1_state()['solution'], 'no solution written' );
  assert_eq( 0, s1_count( 'SELECT COUNT(*) FROM operationRecord' ), 'no operation record' );

  // The import entry outside a transaction is refused too
  $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), 1, 'save_solution_in_import' );
  assert_eq( 'TRANSACTION_REQUIRED', $row['outcome'], 'import refused without a transaction' );
  assert_eq( 0, s1_count( 'SELECT COUNT(*) FROM operationRecord' ), 'still no operation record' );
  assert_eq( 2, s1_count( 'SELECT COUNT(*) FROM solution' ), 'still the two seed solutions' );

  // With autocommit off and no statement yet, the standalone entry owns its transaction
  $db->query( 'SET autocommit = 0' );
  $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ) );
  assert_eq( 'SAVED', $row['outcome'], 'autocommit off, no active transaction' );
  $db->query( 'SET autocommit = 1' );
  assert_eq( 3, s1_count( 'SELECT COUNT(*) FROM solution' ), 'and it committed' );
}

function test_s1_t15_an_import_save_rolls_back_with_its_parent()
{
  $ids = s1_ids();
  // Success inside the outer action, then the outer action fails
  s1_seed();
  $db     = s1_connect();
  $before = s1_state();
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, s1_status( s1_call( $db, 'delete_analyte', 'alice', array( 5 ) ) ), 'unrelated write' );
  $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), 1, 'save_solution_in_import' );
  assert_eq( 'SAVED', $row['outcome'], 'import save' );
  assert_eq( $before, s1_state(), 'provisional: nothing visible to another connection before the outer commit' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, s1_state(), 'solution, links, operation record, revision and the unrelated write are all gone' );

  // A failing child inside the outer action: the call rolls itself back, the outer action rolls back the rest
  foreach ( array( array( 'solutionAnalyte', 2 ), array( 'solutionBuffer', 1 ), array( 'solution', 2 ), array( 'operationRecord', 2 ) ) as $pt )
  {
    s1_seed();
    $db     = s1_connect();
    $before = s1_state();
    $db->query( 'START TRANSACTION' );
    s1_call( $db, 'delete_analyte', 'alice', array( 5 ) );
    s1_arm( $pt[0], $pt[1] );
    $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), 1, 'save_solution_in_import' );
    assert_eq( 'WRITE_FAILED', $row['outcome'], "failing child {$pt[0]}#{$pt[1]}" );
    assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), "{$pt[0]}#{$pt[1]}: the outer transaction is still open (the child never ends it)" );
    assert_eq( $before, s1_state(), "{$pt[0]}#{$pt[1]}: nothing committed" );
    $db->query( 'ROLLBACK' );
    s1_disarm();
    assert_eq( $before, s1_state(), "{$pt[0]}#{$pt[1]}: the whole outer action is gone, including the unrelated write" );
  }

  // Control: the outer commit makes the saved aggregate durable
  s1_seed();
  $db = s1_connect();
  $db->query( 'START TRANSACTION' );
  $guid = uuid();
  assert_eq( 'SAVED', s1_save( $db, 'alice', uuid(), null, s1_create_body( $guid ), 1, 'save_solution_in_import' )['outcome'] );
  $db->query( 'COMMIT' );
  assert_eq( 2, count( s1_solution( $guid )['analytes'] ), 'committed with its parent' );

  // A replayed key inside an import writes nothing
  $db->query( 'START TRANSACTION' );
  $key = uuid();
  $b   = s1_create_body( uuid() );
  s1_save( $db, 'alice', $key, null, $b, 1, 'save_solution_in_import' );
  $db->query( 'COMMIT' );
  $db->query( 'START TRANSACTION' );
  assert_eq( 'REPLAYED', s1_save( $db, 'alice', $key, null, $b, 1, 'save_solution_in_import' )['outcome'], 'replay inside an import' );
  $db->query( 'ROLLBACK' );
}

// ---------------------------------------------------------------------------------------------
// T16: attribution
// ---------------------------------------------------------------------------------------------

function test_s1_t16_every_write_is_attributed_to_the_verified_person()
{
  s1_seed();
  $db   = s1_connect();
  $conn = (int) q1( $db, 'SELECT CONNECTION_ID()' );
  $ids  = s1_ids();
  $expected = array( array( 'operationRecord', 'I', 'claim' ), array( 'solution', 'I', 'create_root' ), array( 'solutionPerson', 'I', 'link_owner' ),
                     array( 'solutionBuffer', 'I', 'link_buffer' ), array( 'solutionAnalyte', 'I', 'upsert_analytes' ),
                     array( 'solutionAnalyte', 'I', 'upsert_analytes' ), array( 'solution', 'U', 'touch_root' ), array( 'operationRecord', 'U', 'record' ) );
  $check = function ( $label, $actor, $fromSeq ) use ( $conn, $expected ) {
    $rows = s1_obs( "seq > $fromSeq" );
    assert_eq( $expected, array_map( function ( $r ) { return array( $r['tbl'], $r['op'], $r['stage'] ); }, $rows ), "$label: the write set is exactly the expected one" );
    foreach ( $rows as $r )
    {
      assert_eq( $actor, (int) $r['actor'], "$label: {$r['tbl']} {$r['op']} carries the verified person" );
      assert_eq( $conn, (int) $r['conn_id'], "$label: the connection" );
      assert_eq( 'us3t_s1_app', $r['sql_login'], "$label: the SQL login is distinct from the person" );
    }
  };
  $seq = function () { $r = s1_obs(); return $r ? (int) end( $r )['seq'] : 0; };

  // A stale acting person and client from the pooled connection must not leak into the save
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $from = $seq();
  $a    = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ) );
  assert_eq( 'SAVED', $a['outcome'] );
  $check( 'alice', 2, $from );

  $db->query( 'SET @US3_ACTING_ID = 2' );
  $from = $seq();
  $c = s1_save( $db, 'carol', uuid(), null, s1_body( 'create', uuid(), 3, array( 'description' => 'carol', 'common_vbar20' => 0.7, 'storage_temp' => null, 'notes' => null ),
                array( 'buffer_guid' => $ids['B3'], 'upsert' => array( array( 'analyte_guid' => $ids['A4'], 'amount' => '2' ), array( 'analyte_guid' => $ids['A1'] , 'amount' => '2' ) ) ) ) );
  assert_eq( 'CONSTITUENT_NOT_PERMITTED', $c['outcome'], 'carol may not use alice\'s analyte' );
  $from = $seq();
  $c = s1_save( $db, 'carol', uuid(), null, s1_body( 'create', uuid(), 3, array( 'description' => 'carol', 'common_vbar20' => 0.7, 'storage_temp' => null, 'notes' => null ),
                array( 'buffer_guid' => $ids['B3'], 'upsert' => array( array( 'analyte_guid' => $ids['A4'], 'amount' => '2' ) ) ) ) );
  assert_eq( 'SAVED', $c['outcome'], 'carol saves her own record' );
  $rows = s1_obs( "seq > $from" );
  assert_eq( 7, count( $rows ), 'carol write count' );
  foreach ( $rows as $r )
    assert_eq( 3, (int) $r['actor'], "carol: {$r['tbl']} {$r['op']} carries carol, not the previous person" );
  $reader = s1_connect( 'reader' );
  assert_eq( array( 2, 3 ), array( (int) q1( $reader, "SELECT rowUpdatedBy FROM solution WHERE solutionID = {$a['solution_id']}" ),
                                   (int) q1( $reader, "SELECT rowUpdatedBy FROM solution WHERE solutionID = {$c['solution_id']}" ) ), 'stored attribution follows the verified person' );

  // Alice again, inside an outer action that rolls back: the observation rows survive, the data does not
  $from = $seq();
  $db->query( 'START TRANSACTION' );
  $i = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), 1, 'save_solution_in_import' );
  assert_eq( 'SAVED', $i['outcome'] );
  $db->query( 'ROLLBACK' );
  $check( 'alice in an import', 2, $from );
  assert_eq( 0, s1_count( "SELECT COUNT(*) FROM solution WHERE solutionID = {$i['solution_id']}" ), 'the rolled-back solution is gone while its observation rows remain' );
  assert_eq( null, $db->query( 'SELECT @s1_verified_actor' )->fetch_row()[0], 'the mirror is cleared on exit' );
}

// ---------------------------------------------------------------------------------------------
// T17: authority
// ---------------------------------------------------------------------------------------------

function test_s1_t17_authority_is_enforced_and_refusals_change_nothing()
{
  s1_seed();
  $db  = s1_connect();
  $ids = s1_ids();
  $rev = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];
  $fields = array( 'description' => 'x', 'common_vbar20' => 0.7, 'storage_temp' => 4, 'notes' => 'x' );
  $cases = array(
    'carol edits alice\'s solution' => array( 'carol', $rev, s1_body( 'edit', $ids['S1'], 2, array( 'notes' => 'hijack' ), array() ), 'NOT_PERMITTED' ),
    'alice uses carol\'s analyte' => array( 'alice', null, s1_create_body( uuid(), array( 'constituents' => (object) array( 'buffer_guid' => $ids['B1'],
                                         'upsert' => array( array( 'analyte_guid' => $ids['A4'], 'amount' => '1' ) ) ) ) ), 'CONSTITUENT_NOT_PERMITTED' ),
    'alice uses carol\'s private buffer' => array( 'alice', null, s1_create_body( uuid(), array( 'constituents' => (object) array( 'buffer_guid' => $ids['B3'] ) ) ), 'CONSTITUENT_NOT_PERMITTED' ),
    'alice edits in carol\'s analyte' => array( 'alice', $rev, s1_body( 'edit', $ids['S1'], 2, array(), array( 'upsert' => array( array( 'analyte_guid' => $ids['A4'], 'amount' => '1' ) ) ) ), 'CONSTITUENT_NOT_PERMITTED' ),
    'level 0 person'              => array( 'zero', null, s1_create_body( uuid() ), 'NOT_PERMITTED' ),
  );
  foreach ( $cases as $label => $c )
  {
    $before = s1_state();
    $row = s1_save( $db, $c[0], uuid(), $c[1], $c[2] );
    assert_eq( $c[3], $row['outcome'], $label );
    assert_eq( null, $row['solution_id'], "$label: no identity" );
    assert_eq( $before, s1_state(), "$label: durable state unchanged" );
  }
  // An unknown person and a wrong password
  $before = s1_state();
  $none = multi( $db, "CALL save_solution( '00000000-0000-4000-8000-0000000000ff', 'x', 1, '" . uuid() . "', NULL, " . s1_literal( $db, s1_json( s1_create_body( uuid() ) ) ) . ')' );
  assert_eq( 'NOT_PERMITTED', $none[0][0]['outcome'], 'unknown person' );
  assert_eq( $before, s1_state(), 'unknown person: unchanged' );

  // Positive: Carol works on her own records; Carol may use Alice's public buffer; an administrator may edit Alice's
  $own = uuid();
  $row = s1_save( $db, 'carol', uuid(), null, s1_body( 'create', $own, 3, $fields,
                  array( 'buffer_guid' => $ids['B3'], 'upsert' => array( array( 'analyte_guid' => $ids['A4'], 'amount' => '1' ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'carol creates her own' );
  $row = s1_save( $db, 'carol', uuid(), $row['revision'], s1_body( 'edit', $own, 3, array( 'notes' => 'mine' ), array( 'buffer_guid' => $ids['B1'] ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'carol edits her own and moves to a public buffer' );
  $row = s1_save( $db, 'admin', uuid(), $rev, s1_body( 'edit', $ids['S1'], 2, array( 'notes' => 'admin' ), array() ) );
  assert_eq( 'SAVED', $row['outcome'], 'an administrator edits another person\'s solution' );
}

// ---------------------------------------------------------------------------------------------
// T18: version compatibility, in SQL
// ---------------------------------------------------------------------------------------------

function test_s1_t18_unsupported_versions_are_refused_before_replay_or_mutation()
{
  s1_seed();
  $db   = s1_connect();
  $key  = uuid();
  $body = s1_create_body( uuid() );
  $one  = s1_save( $db, 'alice', $key, null, $body );
  assert_eq( 'SAVED', $one['outcome'], 'the supported version saves' );
  $before = s1_state();
  foreach ( array( 0, 2, 99, null ) as $v )
  {
    $row = s1_save( $db, 'alice', $key, null, $body, $v );
    assert_eq( 'INCOMPATIBLE_CONTRACT', $row['outcome'], 'version ' . var_export( $v, true ) . ' is refused, not replayed' );
    assert_eq( null, $row['revision'], 'no result disclosed' );
    $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), $v );
    assert_eq( 'INCOMPATIBLE_CONTRACT', $row['outcome'], 'a fresh request at version ' . var_export( $v, true ) );
    $row = s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), $v, 'save_solution_in_import' );
    assert_true( in_array( $row['outcome'], array( 'INCOMPATIBLE_CONTRACT', 'TRANSACTION_REQUIRED' ), true ), 'the import entry refuses too' );
  }
  assert_eq( $before, s1_state(), 'rows, revisions and operation records unchanged' );

  $caps = s1_call( $db, 'solution_save_capabilities', 'alice' )[0];
  assert_eq( array( array( 'OK', 'save_solution', '1' ), array( 'OK', 'save_solution_in_import', '1' ) ),
             array_map( 'array_values', $caps ), 'capability pairs' );
  $bad = multi( $db, "CALL solution_save_capabilities( '" . s1_people()['alice'][0] . "', 'wrong' )" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'capabilities need valid credentials' );
}

// ---------------------------------------------------------------------------------------------
// Request validation: every refusal leaves durable state unchanged
// ---------------------------------------------------------------------------------------------

function test_s1_invalid_requests_are_refused_without_a_write()
{
  s1_seed();
  $db  = s1_connect();
  $ids = s1_ids();
  $rev = (int) s1_connect( 'reader' )->query( 'SELECT rowVersion FROM solution WHERE solutionID = 1' )->fetch_row()[0];
  $mut = function ( $base, $fn ) { $b = $base; $fn( $b ); return $b; };
  $create = s1_create_body( uuid() );
  $edit   = s1_edit_body( $ids['S1'], array( 'notes' => 'n' ), array() );
  $raw    = function ( $body, $from, $to ) { return str_replace( $from, $to, s1_json( $body ) ); };
  $bad = array(
    'unknown top-level member'    => array( null, $mut( $create, function ( &$b ) { $b['extra'] = 1; } ) ),
    'missing member'              => array( null, $mut( $create, function ( &$b ) { unset( $b['fields'] ); } ) ),
    'unknown field'               => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => 'x', 'common_vbar20' => 0.7, 'storage_temp' => 4, 'notes' => 'n', 'colour' => 'red' ); } ) ),
    'repeated field'              => array( null, $raw( $create, '"notes":"n"', '"notes":"n","notes":"m"' ) ),
    'create omits a field'        => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => 'x' ); } ) ),
    'unknown constituents member' => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'colour' => 1 ); } ) ),
    'repeated upsert analyte'     => array( null, $mut( $create, function ( &$b ) { $a = s1_ids()['A1']; $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => $a, 'amount' => '1' ), array( 'analyte_guid' => strtoupper( $a ), 'amount' => '2' ) ) ); } ) ),
    'extra upsert member'         => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => s1_ids()['A1'], 'amount' => '1', 'unit' => 'g' ) ) ); } ) ),
    'create with remove'          => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'remove' => array( s1_ids()['A1'] ) ); } ) ),
    'create without a buffer'     => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array(); } ) ),
    'amount not text'             => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => s1_ids()['A1'], 'amount' => 0.5 ) ) ); } ) ),
    'amount not decimal'          => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => s1_ids()['A1'], 'amount' => '0x10' ) ) ); } ) ),
    'amount negative'             => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => s1_ids()['A1'], 'amount' => '-1' ) ) ); } ) ),
    'amount out of range'         => array( null, $mut( $create, function ( &$b ) { $b['constituents'] = (object) array( 'buffer_guid' => s1_ids()['B1'], 'upsert' => array( array( 'analyte_guid' => s1_ids()['A1'], 'amount' => '1e99' ) ) ); } ) ),
    'description empty'           => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => '  ', 'common_vbar20' => 0.7, 'storage_temp' => 4, 'notes' => 'n' ); } ) ),
    'description too long'        => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => str_repeat( 'x', 81 ), 'common_vbar20' => 0.7, 'storage_temp' => 4, 'notes' => 'n' ); } ) ),
    'vbar negative'               => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => 'x', 'common_vbar20' => -0.1, 'storage_temp' => 4, 'notes' => 'n' ); } ) ),
    'vbar as text'                => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => 'x', 'common_vbar20' => '0.7', 'storage_temp' => 4, 'notes' => 'n' ); } ) ),
    'bad intent'                  => array( null, $mut( $create, function ( &$b ) { $b['intent'] = 'update'; } ) ),
    'bad GUID'                    => array( null, $mut( $create, function ( &$b ) { $b['solution_guid'] = 'not-a-guid'; } ) ),
    'owner as text'               => array( null, $mut( $create, function ( &$b ) { $b['owner_id'] = '2'; } ) ),
    'not JSON'                    => array( null, '{"intent":' ),
    'JSON array'                  => array( null, '[]' ),
    'create with a revision'      => array( 5, $create ),
    'edit without a revision'     => array( null, $edit ),
    'edit that changes nothing'   => array( $rev, s1_edit_body( $ids['S1'], array(), array() ) ),
    'edit upserts and removes one analyte' => array( $rev, s1_edit_body( $ids['S1'], array(), array( 'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '1' ) ), 'remove' => array( $ids['A1'] ) ) ) ),
    'edit removes an analyte the solution lacks' => array( $rev, s1_edit_body( $ids['S1'], array(), array( 'remove' => array( $ids['A3'] ) ) ) ),
    'edit names another owner'    => array( $rev, s1_body( 'edit', $ids['S1'], 3, array( 'notes' => 'x' ), array() ) ),
  );
  foreach ( $bad as $label => $c )
  {
    $before = s1_state();
    $row = s1_save( $db, 'alice', uuid(), $c[0], $c[1] );
    assert_eq( 'INVALID_PAYLOAD', $row['outcome'], $label );
    assert_eq( $before, s1_state(), "$label: durable state unchanged" );
  }
  // A request key that is not a GUID
  assert_eq( 'INVALID_PAYLOAD', s1_save( $db, 'alice', 'not-a-key', null, $create )['outcome'], 'bad request key' );

  // Other typed outcomes
  $typed = array(
    'duplicate GUID on create'    => array( null, s1_create_body( $ids['S1'] ), 'DUPLICATE_GUID' ),
    'edit of a missing solution'  => array( $rev, s1_edit_body( uuid(), array( 'notes' => 'x' ), array() ), 'NOT_FOUND' ),
    'missing buffer'              => array( null, s1_create_body( uuid(), array( 'constituents' => (object) array( 'buffer_guid' => uuid() ) ) ), 'CONSTITUENT_NOT_FOUND' ),
    'missing analyte'             => array( null, s1_create_body( uuid(), array( 'constituents' => (object) array( 'buffer_guid' => $ids['B1'], 'upsert' => array( array( 'analyte_guid' => uuid(), 'amount' => '1' ) ) ) ) ), 'CONSTITUENT_NOT_FOUND' ),
    'stale revision'              => array( $rev - 1, s1_edit_body( $ids['S1'], array( 'notes' => 'x' ), array() ), 'STALE_REVISION' ),
  );
  foreach ( $typed as $label => $c )
  {
    $before = s1_state();
    assert_eq( $c[2], s1_save( $db, 'alice', uuid(), $c[0], $c[1] )['outcome'], $label );
    assert_eq( $before, s1_state(), "$label: durable state unchanged" );
  }
}

// ---------------------------------------------------------------------------------------------
// Zero amounts: the desktop amount control starts at 0 and saves it as entered
// ---------------------------------------------------------------------------------------------

function test_s1_a_zero_amount_is_kept_next_to_a_positive_one()
{
  s1_seed();
  $db   = s1_connect();
  $ids  = s1_ids();
  $guid = uuid();
  $row  = s1_save( $db, 'alice', uuid(), null, s1_create_body( $guid, array( 'constituents' => (object) array( 'buffer_guid' => $ids['B1'],
            'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '0' ), array( 'analyte_guid' => $ids['A2'], 'amount' => '0.5' ) ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'zero and positive amounts save' );
  $s = s1_solution( $guid );
  assert_eq( array( 0.0, s1_float( '0.5' ) ), array_map( function ( $a ) { return (float) $a['amount_exact']; }, $s['analytes'] ), 'both stored' );
  // Editing the zero amount to a positive one, and back, round-trips
  $e = s1_save( $db, 'alice', uuid(), $row['revision'], s1_edit_body( $guid, array(), array( 'upsert' => array( array( 'analyte_guid' => $ids['A2'], 'amount' => '0' ) ) ) ) );
  assert_eq( 'SAVED', $e['outcome'], 'positive to zero' );
  assert_eq( array( 0.0, 0.0 ), array_map( function ( $a ) { return (float) $a['amount_exact']; }, s1_solution( $guid )['analytes'] ), 'stored zeros' );
}

// ---------------------------------------------------------------------------------------------
// The retry digest covers every entry, whatever the session's group_concat_max_len
// ---------------------------------------------------------------------------------------------

function test_s1_the_request_digest_does_not_depend_on_group_concat_max_len()
{
  s1_seed();
  $f = s1_connect( 'fixture' );
  $ids = s1_ids();
  // Many analytes, so a short group_concat limit would cut the sorted list
  $up = array();
  for ( $i = 10; $i < 40; $i++ )
  {
    $g = sprintf( '00000000-0000-4000-8000-0000000a%04d', $i );
    $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, description ) VALUES ( $i, '$g', 'x$i' )" );
    $f->query( "INSERT INTO analytePerson ( analyteID, personID ) VALUES ( $i, 2 )" );
    $up[] = array( 'analyte_guid' => $g, 'amount' => '1' );
  }
  $db = s1_connect();
  $db->query( 'SET SESSION group_concat_max_len = 100' );
  $key  = uuid();
  $guid = uuid();
  $mk   = function ( $list ) use ( $guid, $ids ) { return s1_create_body( $guid, array( 'constituents' => (object) array( 'buffer_guid' => $ids['B1'], 'upsert' => $list ) ) ); };
  $body = $mk( $up );
  $one  = s1_save( $db, 'alice', $key, null, $body );
  assert_eq( 'SAVED', $one['outcome'], 'save' );
  $state = s1_state();

  // Change only the last entry of the sorted list
  $l2 = $up; $l2[29]['amount'] = '2';
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $key, null, $mk( $l2 ) )['outcome'], 'a change in the last upsert entry is a conflict' );
  $l3 = $up; $l3[0]['amount'] = '2';
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $key, null, $mk( $l3 ) )['outcome'], 'a change in the first entry is a conflict' );
  $again = s1_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $again['outcome'], 'the original request still replays' );
  assert_eq( array( $one['solution_id'], $one['revision'] ), array( $again['solution_id'], $again['revision'] ), 'original receipt' );
  assert_eq( $state, s1_state(), 'stored state unchanged by the conflicts' );

  // The same for the remove list of an edit
  $rm = array_map( function ( $a ) { return $a['analyte_guid']; }, $up );
  $ekey  = uuid();
  $edit  = s1_edit_body( $guid, array(), array( 'remove' => array_slice( $rm, 0, 29 ) ) );
  $saved = s1_save( $db, 'alice', $ekey, $one['revision'], $edit );
  assert_eq( 'SAVED', $saved['outcome'], 'edit removes 29' );
  $edit2 = s1_edit_body( $guid, array(), array( 'remove' => array_slice( $rm, 0, 28 ) ) );
  assert_eq( 'KEY_CONFLICT', s1_save( $db, 'alice', $ekey, $one['revision'], $edit2 )['outcome'], 'a shorter remove list is a conflict' );
}

// ---------------------------------------------------------------------------------------------
// A real deadlock inside an import ends the whole transaction
// ---------------------------------------------------------------------------------------------

function test_s1_a_deadlock_in_an_import_reports_transaction_lost_and_leaves_the_connection_clean()
{
  $ids = s1_ids();
  for ( $attempt = 0; $attempt < 6; $attempt++ )
  {
    s1_seed();
    $a = s1_connect();               // the importer
    $x = s1_connect( 'fixture' );    // the competing session
    $a->query( 'SET @US3_COORDINATED = 7' );
    $a->query( 'SET @US3_ACTING_ID = 2' );
    $x->query( 'START TRANSACTION' );
    // Make X the heavier transaction, so InnoDB picks the importer as the victim
    // InnoDB counts a transaction that touched a MyISAM table as heavier; the importer has (the observation
    // tables), so the competitor must have too for its size to decide the victim
    $x->query( "INSERT INTO s1_obs ( conn_id, sql_login, tbl, op ) VALUES ( 0, 'competitor', 'none', 'I' )" );
    $x->query( "UPDATE analyte SET description = CONCAT( description, 'x' ) WHERE analyteID BETWEEN 2 AND 6" );
    for ( $i = 0; $i < 200; $i++ )
      $x->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'weight$i' )" );

    $a->query( 'START TRANSACTION' );
    // The save locks buffer 1, then analyte 1, then analyte 2, where it waits for X
    s1_async( $a, s1_save_sql( $a, 'alice', uuid(), null, s1_create_body( uuid() ), 'save_solution_in_import' ) );
    usleep( 1000000 );
    $dead = false;
    try
    {
      $x->query( 'SELECT bufferID FROM buffer WHERE bufferID = 1 FOR UPDATE' );   // closes the cycle
    }
    catch ( mysqli_sql_exception $e )
    {
      $dead = true;                  // X was the victim; try again
    }
    $rows = s1_reap( $a );
    $x->query( 'ROLLBACK' );
    if ( $dead || $rows[0]['outcome'] !== 'TRANSACTION_LOST' )
    {
      $why = ( $dead ? 'competitor was the victim' : 'importer outcome ' . $rows[0]['outcome'] ) . "; ";
      $a->query( 'ROLLBACK' );
      continue;
    }
    assert_eq( 'TRANSACTION_LOST', $rows[0]['outcome'], 'the importer is told its whole transaction is gone' );
    assert_eq( 0, (int) q1( $a, 'SELECT @@in_transaction' ), 'InnoDB ended the transaction' );
    assert_eq( 7, (int) q1( $a, 'SELECT @US3_COORDINATED' ), 'the coordination state is restored' );
    assert_eq( 2, (int) q1( $a, 'SELECT @US3_ACTING_ID' ), 'the acting person is restored' );
    assert_eq( null, q1( $a, 'SELECT @s1_verified_actor' ), 'the attribution mirror is cleared' );
    assert_eq( 1213, (int) q1( $a, 'SELECT @US3_LAST_ERRNO' ), 'the original deadlock error is kept' );
    assert_eq( 0, s1_count( 'SELECT COUNT(*) FROM operationRecord' ) + s1_count( 'SELECT COUNT(*) FROM solution WHERE solutionID > 2' ), 'nothing committed' );

    // The same connection then serves another person, attributed to that person
    $a->query( 'SET @US3_ACTING_ID = NULL' );
    $f = s1_connect( 'fixture' );
    $f->query( 'TRUNCATE TABLE s1_obs' );
    $row = s1_save( $a, 'carol', uuid(), null, s1_body( 'create', uuid(), 3, array( 'description' => 'c', 'common_vbar20' => 0.7, 'storage_temp' => null, 'notes' => null ),
                    array( 'buffer_guid' => $ids['B3'], 'upsert' => array( array( 'analyte_guid' => $ids['A4'], 'amount' => '2' ) ) ) ) );
    assert_eq( 'SAVED', $row['outcome'], 'the next person saves on the same connection' );
    foreach ( s1_obs() as $o )
      assert_eq( 3, (int) $o['actor'], "{$o['tbl']} {$o['op']} carries the new person" );
    return;
  }
  throw new TestFailure( 'could not make the importer the deadlock victim in 6 attempts (last: ' . ( $why ?? '?' ) . ')' );
}

// ---------------------------------------------------------------------------------------------
// Create owner: the same decision as new_solution, which only verifies the caller
// ---------------------------------------------------------------------------------------------

function test_s1_create_owner_decision_equals_new_solution()
{
  s1_seed();
  $db     = s1_connect();
  $legacy = s1_connect( 'legacy' );
  $ids    = s1_ids();
  // Only the public buffer, so the constituent checks do not decide
  list( $n, $accepted ) = compare_create_decisions( array( 'alice', 'carol', 'admin', 'zero' ), array( 2, 3, 4, 99 ),
    function ( $who, $owner ) use ( $legacy ) {
      return (int) s1_call( $legacy, 'new_solution', $who, array( uuid(), 'Legacy', 0.73, 4, 'n', 0, 0, $owner ) )[0][0]['status'];
    },
    function ( $who, $owner ) use ( $db, $ids ) {
      return s1_save( $db, $who, uuid(), null, s1_body( 'create', uuid(), $owner,
        array( 'description' => 'S-new', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' ),
        array( 'buffer_guid' => $ids['B1'] ) ) )['outcome'];
    } );
  assert_eq( 16, $n, 'the whole matrix ran' );
  assert_eq( 9, $accepted, 'three verified callers may create for each of the three people' );
  $g = uuid();
  assert_eq( 'SAVED', s1_save( $db, 'carol', uuid(), null, s1_body( 'create', $g, 2,
    array( 'description' => 'S-new', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' ), array( 'buffer_guid' => $ids['B1'] ) ) )['outcome'], 'carol creates for alice' );
  assert_eq( 2, (int) s1_connect( 'reader' )->query( "SELECT personID FROM solutionPerson sp JOIN solution s USING ( solutionID ) WHERE s.solutionGUID = '$g'" )->fetch_row()[0], 'the solution is alice\'s' );
}

// ---------------------------------------------------------------------------------------------
// Revision read: the value save_solution expects, with the access of get_solution
// ---------------------------------------------------------------------------------------------

function s1_revision_read( $db, $who, $id, $password = null )
{
  $p = s1_people()[ $who ];
  return multi( $db, 'CALL get_solution_revision( ' . sql_literal( $db, $p[0] ) . ', ' . sql_literal( $db, $password ?? $p[1] ) . ", $id )" )[0][0];
}

function s1_stored_revision( $id )
{
  return (int) s1_connect( 'reader' )->query( "SELECT rowVersion FROM solution WHERE solutionID = $id" )->fetch_row()[0];
}

function test_s1_get_solution_revision_follows_get_solution_access()
{
  s1_seed();
  $db     = s1_connect();
  $legacy = s1_connect( 'legacy' );
  $n      = 0;
  // S-1 and S-2 are alice's
  foreach ( array( 'alice', 'carol', 'admin', 'zero' ) as $who )
    foreach ( array( 1, 2 ) as $id )
    {
      $sets = s1_call( $legacy, 'get_solution', $who, array( $id ) );
      $info = (int) $sets[0][0]['status'] === 0 && count( $sets ) > 1 ? 0 : 1;
      $row  = s1_revision_read( $db, $who, $id );
      assert_eq( $info === 0 ? 'OK' : 'NOT_PERMITTED', $row['outcome'], "$who reads solution $id as get_solution allows" );
      assert_eq( $info === 0 ? s1_stored_revision( $id ) : null, $row['revision'] === null ? null : (int) $row['revision'], "$who reads solution $id: the stored revision only when allowed" );
      assert_eq( $info === 0 ? 2 : null, ( $row['ownerID'] ?? null ) === null ? null : (int) $row['ownerID'], "$who reads solution $id: the owner only when allowed" );
      $n++;
    }
  assert_eq( 8, $n, 'the whole matrix ran' );
  assert_eq( 'NOT_FOUND', s1_revision_read( $db, 'alice', 99 )['outcome'], 'no such solution' );
  assert_eq( null, s1_revision_read( $db, 'alice', 99 )['ownerID'], 'no owner for a missing solution' );
  assert_eq( 'NOT_PERMITTED', s1_revision_read( $db, 'alice', 1, 'wrong' )['outcome'], 'bad credential' );
  assert_eq( 'NOT_PERMITTED', s1_revision_read( $db, 'alice', 99, 'wrong' )['outcome'], 'bad credential on a missing solution' );
}

function test_s1_the_revision_read_is_the_revision_the_next_edit_expects()
{
  s1_seed();
  $db   = s1_connect();
  $ids  = s1_ids();
  $rev  = (int) s1_revision_read( $db, 'alice', 1 )['revision'];
  assert_eq( 2, (int) s1_revision_read( $db, 'admin', 1 )['ownerID'], 'an admin reads the stored owner, not their own ID' );
  $edit = s1_save( $db, 'alice', uuid(), $rev, s1_edit_body( $ids['S1'], array( 'notes' => 'first' ), array() ) );
  assert_eq( 'SAVED', $edit['outcome'], 'an edit at the read revision' );
  assert_eq( (int) $edit['revision'], (int) s1_revision_read( $db, 'alice', 1 )['revision'], 'the read after the save equals the save result' );
  assert_eq( 'STALE_REVISION', s1_save( $db, 'alice', uuid(), $rev, s1_edit_body( $ids['S1'], array( 'notes' => 'second' ), array() ) )['outcome'], 'the earlier revision is stale' );
  $again = (int) s1_revision_read( $db, 'alice', 1 )['revision'];
  assert_eq( 'SAVED', s1_save( $db, 'alice', uuid(), $again, s1_edit_body( $ids['S1'], array( 'notes' => 'second' ), array() ) )['outcome'], 'an edit at the re-read revision' );
}
