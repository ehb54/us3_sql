<?php
// Atomic buffer save (save_buffer, save_buffer_in_import, buffer_save_capabilities).
// Run with: php tests/run.php bs_
//
// The cases follow the S1 test plan structure for buffers. The tests use their own database, loaded from this
// checkout plus tests/fixtures/buffer_hooks.sql (observation and failure injection, test only), and four
// logins: the application account (EXECUTE on the buffer allowlist only), an independent reader (SELECT
// only), a fixture account and the shipped desktop principal. Every assertion on durable state reads through
// the reader. Account and database names are unique to this file.

function bs_name()
{
  return cfg( 'db' ) . '_bs';
}

function bs_logins()
{
  return array( 'app'     => array( 'us3t_bs_app',     'bs-app-pw' ),
                'reader'  => array( 'us3t_bs_reader',  'bs-reader-pw' ),
                'fixture' => array( 'us3t_bs_fixture', 'bs-fixture-pw' ),
                'legacy'  => array( 'us3t_bs_legacy',  'bs-legacy-pw' ) );
}

function bs_allowlist()
{
  return array( 'validate_user', 'get_user_info', 'buffer_save_capabilities', 'save_buffer',
                'save_buffer_in_import', 'delete_buffer', 'save_solution', 'get_buffer_revision' );
}

function bs_connect( $who = 'app', $name = null )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name ?: bs_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = bs_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, $name ?: bs_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, level
function bs_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
  );
}

function bs_insert_people( $root )
{
  foreach ( bs_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
}

function bs_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = bs_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/buffer_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  bs_insert_people( $root );
  foreach ( bs_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . bs_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . bs_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . bs_logins()['legacy'][0] . "'@'%'" );
  foreach ( bs_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . bs_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . bs_name() . '`' );
    foreach ( bs_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function bs_ids()
{
  return array( 'B1' => '00000000-0000-4000-8000-0000000c0001', 'B2' => '00000000-0000-4000-8000-0000000c0002',
                'B3' => '00000000-0000-4000-8000-0000000c0003',
                'A1' => '00000000-0000-4000-8000-0000000a0001', 'S1' => '00000000-0000-4000-8000-0000000e0001' );
}

// Resets data to the seed. Components 1 to 4 are shared reference data. Alice owns B1 (public) and B2 (private,
// used by solution S-1); Carol owns B3 (private). B1 has a spectrum and an extinction profile.
function bs_seed()
{
  bs_boot();
  $f   = bs_connect( 'fixture' );
  $ids = bs_ids();
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'bufferLink', 'bufferPerson', 'buffer', 'bufferComponent', 'solutionAnalyte', 'solutionBuffer',
                   'solutionPerson', 'solution', 'analytePerson', 'analyte', 'operationRecord', 'extinctionProfile',
                   'spectrum', 'bs_obs', 'bs_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  foreach ( array( 1 => 'NaCl', 2 => 'Tris', 3 => 'EDTA', 4 => 'Glycerol' ) as $id => $d )
    $f->query( "INSERT INTO bufferComponent ( bufferComponentID, units, description, viscosity, density, c_range, gradientForming )
                VALUES ( $id, 'mM', '$d', '0 0 0 0 0 0', '0 0 0 0 0 0', '0.0 - 1000.0 mM', 0 )" );
  foreach ( array( 'B1' => array( 1, 2, 0, 'Alice B1' ), 'B2' => array( 2, 2, 1, 'Alice B2' ), 'B3' => array( 3, 3, 1, 'Carol B3' ) ) as $k => $b )
  {
    $f->query( "INSERT INTO buffer ( bufferID, bufferGUID, description, compressibility, pH, viscosity, density, manual )
                VALUES ( {$b[0]}, '{$ids[$k]}', '{$b[3]}', 4.5e-6, 7.0, 1.02, 1.005, 0 )" );
    $f->query( "INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( {$b[0]}, {$b[1]}, {$b[2]} )" );
  }
  $f->query( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( 1, 1, 10 ), ( 1, 2, 0.12345679 ), ( 2, 3, 2 ), ( 3, 1, 5 )" );
  $f->query( "INSERT INTO extinctionProfile ( componentID, componentType, valueType, xml ) VALUES ( 1, 'Buffer', 'molarExtinction', '<profile>kept</profile>' )" );
  $f->query( "INSERT INTO spectrum ( componentID, componentType, opticsType, lambda, molarCoefficient ) VALUES ( 1, 'Buffer', 'Extinction', 280, 1.5 )" );

  $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, description, vbar ) VALUES ( 1, '{$ids['A1']}', 'A1', 0.73 )" );
  $f->query( 'INSERT INTO analytePerson ( analyteID, personID ) VALUES ( 1, 2 )' );
  $f->query( "INSERT INTO solution ( solutionID, solutionGUID, description, commonVbar20, storageTemp, notes ) VALUES ( 1, '{$ids['S1']}', 'S-1', 0.73, 4, 'seed' )" );
  $f->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 1, 2 )' );
  $f->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 1, 2 )' );
  $f->query( 'INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 1, 1, 0.5 )' );
  $f->close();
}

function bs_json( $payload )
{
  return json_encode( $payload, JSON_UNESCAPED_SLASHES );
}

// CALL a procedure as a person, returning every result set
function bs_call( $db, $proc, $who, $args = array() )
{
  $p   = bs_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function bs_save_sql( $db, $who, $key, $revision, $body, $entry = 'save_buffer' )
{
  $p = bs_people()[ $who ];
  return "CALL $entry(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                   array( $p[0], $p[1], 1, $key, $revision, is_array( $body ) ? bs_json( $body ) : $body ) ) ) . ')';
}

// save_buffer (or the import entry) and return its one result row
function bs_save( $db, $who, $key, $revision, $payload, $version = 1, $entry = 'save_buffer' )
{
  $sets = bs_call( $db, $entry, $who, array( $version, $key, $revision, is_array( $payload ) ? bs_json( $payload ) : $payload ) );
  assert_eq( 1, count( $sets ), "$entry returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$entry returns one row" );
  return $sets[0][0];
}

// A payload array. $fields and $comps are PHP arrays; empty ones encode as objects.
function bs_body( $intent, $guid, $owner, $fields, $comps )
{
  return array( 'intent' => $intent, 'buffer_guid' => $guid, 'owner_id' => $owner,
                'fields' => (object) $fields, 'components' => (object) $comps );
}

function bs_fields( $over = array() )
{
  return array_merge( array( 'description' => 'Buf new', 'compressibility' => '4.5e-06', 'ph' => '7.4', 'density' => '1.005',
                             'viscosity' => '1.02', 'manual' => 0, 'private' => 1 ), $over );
}

function bs_up( $id, $conc )
{
  return array( 'component_id' => $id, 'concentration' => $conc );
}

function bs_create_body( $guid = null, $over = array() )
{
  $body = bs_body( 'create', $guid ?: uuid(), 2, bs_fields(), array( 'upsert' => array( bs_up( 1, '20' ), bs_up( 2, '0.5' ) ) ) );
  foreach ( $over as $k => $v )
    $body[ $k ] = $v;
  return $body;
}

function bs_edit_body( $guid, $fields, $comps )
{
  return bs_body( 'edit', $guid, 2, $fields, $comps );
}

// The durable state the independent reader sees: every table the save touches or must preserve.
function bs_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: bs_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'buffer'            => 'SELECT *, compressibility + 0e0 AS c_e, pH + 0e0 AS ph_e, density + 0e0 AS d_e, viscosity + 0e0 AS v_e FROM buffer ORDER BY bufferID',
    'bufferPerson'      => 'SELECT * FROM bufferPerson ORDER BY bufferID',
    'bufferLink'        => 'SELECT *, concentration + 0e0 AS conc_e FROM bufferLink ORDER BY bufferID, bufferComponentID',
    'bufferComponent'   => 'SELECT * FROM bufferComponent ORDER BY bufferComponentID',
    'extinctionProfile' => 'SELECT * FROM extinctionProfile ORDER BY profileID',
    'spectrum'          => 'SELECT * FROM spectrum ORDER BY spectrumID',
    'solution'          => 'SELECT * FROM solution ORDER BY solutionID',
    'solutionBuffer'    => 'SELECT * FROM solutionBuffer ORDER BY solutionID',
    'operationRecord'   => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

// One buffer as the reader sees it
function bs_buffer( $guid )
{
  $reader = bs_connect( 'reader' );
  $row    = q( $reader, "SELECT *, compressibility + 0e0 AS c_e, pH + 0e0 AS ph_e, density + 0e0 AS d_e, viscosity + 0e0 AS v_e FROM buffer WHERE bufferGUID = '$guid'" );
  $id     = $row ? (int) $row[0]['bufferID'] : 0;
  $out    = array( 'buffer' => $row ? $row[0] : null,
                   'person' => q( $reader, "SELECT personID, private FROM bufferPerson WHERE bufferID = $id" ),
                   'links'  => q( $reader, "SELECT bufferComponentID, concentration + 0e0 AS conc_e, rowVersion FROM bufferLink WHERE bufferID = $id ORDER BY bufferComponentID" ) );
  $reader->close();
  return $out;
}

function bs_count( $sql )
{
  $reader = bs_connect( 'reader' );
  $n      = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

function bs_rev( $id )
{
  return (int) bs_count( "SELECT rowVersion FROM buffer WHERE bufferID = $id" );
}

// The stored single-precision value of a decimal text, as a double
function bs_f32( $text )
{
  return unpack( 'f', pack( 'f', (float) $text ) )[1];
}

function assert_f32( $text, $actual, $msg = '' )
{
  $e = bs_f32( $text );
  if ( abs( $e - (float) $actual ) > 1e-9 * max( 1.0, abs( $e ) ) )
    throw new TestFailure( ( $msg ? "$msg: " : '' ) . "expected the FLOAT of $text ($e), got $actual" );
}

function bs_obs( $where = '1' )
{
  $reader = bs_connect( 'reader' );
  $rows   = q( $reader, "SELECT * FROM bs_obs WHERE $where ORDER BY seq" );
  $reader->close();
  return $rows;
}

function bs_clear_obs()
{
  $f = bs_connect( 'fixture' );
  $f->query( 'DELETE FROM bs_obs' );
  $f->close();
}

function bs_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = bs_connect( 'fixture' );
  $f->query( "INSERT INTO bs_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function bs_disarm()
{
  $f = bs_connect( 'fixture' );
  $f->query( 'DELETE FROM bs_fail' );
  $f->close();
}

function bs_async( $db, $sql )
{
  $db->query( $sql, MYSQLI_ASYNC );
}

function bs_reap( $db )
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

function bs_error_code( callable $fn )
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
// Characterization of the current write path: new_buffer, add_buffer_component, update_buffer,
// delete_buffer_components and the extinction profile procedures, called as the desktop does
// ---------------------------------------------------------------------------------------------

function bs_legacy( $db, $proc, $args )
{
  $sets = bs_call( $db, $proc, 'alice', $args );
  return (int) $sets[0][0]['status'];
}

function test_bs_t1_legacy_create_and_edit_are_the_oracle()
{
  bs_seed();
  $legacy = bs_connect( 'legacy' );
  $guid   = uuid();
  // Desktop format: compressibility 'e' 4, pH 'f' 4, density 'f' 6, viscosity 'f' 5, concentration 'f' 5
  assert_eq( 0, bs_legacy( $legacy, 'new_buffer', array( $guid, 'Legacy', '4.5000e-06', '7.4000', '1.005000', '1.02000', 0, 1, 2 ) ), 'new_buffer' );
  $id = (int) q1( $legacy, 'SELECT @LAST_INSERT_ID' );
  $rev_root = bs_rev( $id );
  assert_eq( 0, bs_legacy( $legacy, 'add_buffer_component', array( $id, 1, '20.00000' ) ), 'add component 1' );
  assert_eq( 0, bs_legacy( $legacy, 'add_buffer_component', array( $id, 2, '0.12346' ) ), 'add component 2' );
  $created = bs_buffer( $guid );
  assert_eq( array( array( 'personID' => 2, 'private' => 1 ) ), $created['person'], 'new_buffer writes the owner link with the private flag' );
  assert_eq( 2, count( $created['links'] ), 'one bufferLink row per component' );
  assert_f32( '0.12346', $created['links'][1]['conc_e'], 'concentration stored as FLOAT' );
  assert_f32( '1.005000', $created['buffer']['d_e'], 'density stored as FLOAT' );
  $child_moves_root = bs_rev( $id ) !== $rev_root;

  // The desktop edit: update_buffer rewrites every column, then the component list is replaced
  $f = bs_connect( 'fixture' );
  $f->query( "INSERT INTO extinctionProfile ( componentID, componentType, valueType, xml ) VALUES ( $id, 'Buffer', 'molarExtinction', '<p/>' )" );
  assert_eq( 0, bs_legacy( $legacy, 'update_buffer', array( $id, 'Legacy 2', '4.5000e-06', '7.0000', '1.005000', '1.02000', 1, 0 ) ), 'update_buffer' );
  assert_eq( 0, bs_legacy( $legacy, 'delete_buffer_components', array( $id ) ), 'delete_buffer_components' );
  assert_eq( 0, bs_legacy( $legacy, 'add_buffer_component', array( $id, 2, '1.00000' ) ), 'add replacement' );
  $edited = bs_buffer( $guid );
  assert_eq( 'Legacy 2', $edited['buffer']['description'], 'description rewritten' );
  assert_eq( 1, (int) $edited['buffer']['manual'], 'manual rewritten' );
  assert_eq( array( array( 'personID' => 2, 'private' => 0 ) ), $edited['person'], 'owner kept, private rewritten' );
  assert_eq( array( 2 ), array_map( 'intval', array_column( $edited['links'], 'bufferComponentID' ) ), 'the component list is replaced, not merged' );
  assert_eq( 1, bs_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentID = $id AND componentType = 'Buffer'" ), 'the profile survives the edit' );
  echo '     (T1 oracle: legacy child writes ' . ( $child_moves_root ? 'do' : 'do NOT' ) . " advance the buffer revision; update_buffer does)\n";

  // The same inputs through save_buffer store the same values
  $db  = bs_connect();
  $new = uuid();
  $row = bs_save( $db, 'alice', uuid(), null, bs_body( 'create', $new, 2,
           array( 'description' => 'Legacy', 'compressibility' => '4.5000e-06', 'ph' => '7.4000', 'density' => '1.005000',
                  'viscosity' => '1.02000', 'manual' => 0, 'private' => 1 ),
           array( 'upsert' => array( bs_up( 1, '20.00000' ), bs_up( 2, '0.12346' ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'save outcome' );
  $mine = bs_buffer( $new );
  foreach ( array( 'description', 'c_e', 'ph_e', 'd_e', 'v_e', 'manual' ) as $c )
    assert_eq( $created['buffer'][ $c ], $mine['buffer'][ $c ], "stored $c equals the legacy path" );
  assert_eq( $created['person'], $mine['person'], 'owner link equals the legacy path' );
  assert_eq( array_column( $created['links'], 'conc_e' ), array_column( $mine['links'], 'conc_e' ), 'stored FLOATs equal the legacy path' );
}

// ---------------------------------------------------------------------------------------------
// Create, edit, clear, remove child, reopen
// ---------------------------------------------------------------------------------------------

function test_bs_create_with_existing_components()
{
  bs_seed();
  $db     = bs_connect();
  $before = bs_state();
  $guid   = uuid();
  $key    = uuid();
  $row    = bs_save( $db, 'alice', $key, null, bs_create_body( $guid ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( $guid, $row['buffer_guid'], 'identity' );

  $b = bs_buffer( $guid );
  assert_eq( (int) $row['buffer_id'], (int) $b['buffer']['bufferID'], 'returned ID' );
  assert_eq( 'Buf new', $b['buffer']['description'], 'description' );
  assert_f32( '4.5e-06', $b['buffer']['c_e'], 'compressibility' );
  assert_f32( '7.4', $b['buffer']['ph_e'], 'pH' );
  assert_f32( '1.005', $b['buffer']['d_e'], 'density' );
  assert_f32( '1.02', $b['buffer']['v_e'], 'viscosity' );
  assert_eq( 0, (int) $b['buffer']['manual'], 'manual' );
  assert_eq( array( array( 'personID' => 2, 'private' => 1 ) ), $b['person'], 'owner link' );
  assert_eq( array( 1, 2 ), array_map( 'intval', array_column( $b['links'], 'bufferComponentID' ) ), 'component rows' );
  assert_f32( '20', $b['links'][0]['conc_e'], 'concentration 1' );
  assert_f32( '0.5', $b['links'][1]['conc_e'], 'concentration 2' );
  assert_eq( (int) $b['buffer']['rowVersion'], (int) $row['revision'], 'returned revision is the root revision' );
  $rec = q( bs_connect( 'reader' ), 'SELECT * FROM operationRecord' );
  assert_eq( 1, count( $rec ), 'one operation record' );
  assert_eq( 'buffer.save', $rec[0]['kind'], 'record kind' );
  assert_eq( 2, (int) $rec[0]['actingPersonID'], 'record actor' );

  $after = bs_state();
  foreach ( array( 'bufferComponent', 'extinctionProfile', 'spectrum', 'solution', 'solutionBuffer' ) as $t )
    assert_eq( $before[ $t ], $after[ $t ], "$t unchanged" );
  assert_eq( $before['buffer'], array_slice( $after['buffer'], 0, 3 ), 'seed buffers unchanged' );
  assert_eq( count( $before['bufferLink'] ) + 2, count( $after['bufferLink'] ), 'two new links only' );
}

function test_bs_edit_changes_fields_and_links_and_leaves_siblings_alone()
{
  bs_seed();
  $db    = bs_connect();
  $ids   = bs_ids();
  $rev   = bs_rev( 1 );
  $keep  = q( bs_connect( 'reader' ), 'SELECT *, concentration + 0e0 AS e FROM bufferLink WHERE bufferID = 1 AND bufferComponentID = 1' );
  $cat   = bs_state();
  bs_clear_obs();
  // Replace component 2 by component 3, change a property and the private flag
  $row = bs_save( $db, 'alice', uuid(), $rev, bs_edit_body( $ids['B1'], array( 'ph' => '8.0', 'private' => 1 ),
           array( 'remove' => array( 2 ), 'upsert' => array( bs_up( 3, '1.5' ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'edit outcome' );
  assert_eq( 1, (int) $row['buffer_id'], 'same identity' );

  $reader = bs_connect( 'reader' );
  assert_eq( $keep, q( $reader, 'SELECT *, concentration + 0e0 AS e FROM bufferLink WHERE bufferID = 1 AND bufferComponentID = 1' ), 'sibling link unchanged byte for byte' );
  assert_eq( array( 1, 3 ), array_map( 'intval', array_column( q( $reader, 'SELECT bufferComponentID FROM bufferLink WHERE bufferID = 1 ORDER BY 1' ), 'bufferComponentID' ) ), 'exactly component 2 removed, 3 added' );
  assert_f32( '8.0', q1( $reader, 'SELECT pH + 0e0 FROM buffer WHERE bufferID = 1' ), 'pH changed' );
  assert_eq( 'Alice B1', q1( $reader, 'SELECT description FROM buffer WHERE bufferID = 1' ), 'omitted description kept' );
  assert_eq( 1, (int) q1( $reader, 'SELECT private FROM bufferPerson WHERE bufferID = 1' ), 'private flag changed' );
  assert_eq( 2, (int) q1( $reader, 'SELECT personID FROM bufferPerson WHERE bufferID = 1' ), 'owner unchanged' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );
  assert_eq( (int) $row['revision'], bs_rev( 1 ), 'returned revision is stored' );
  $after = bs_state();
  foreach ( array( 'bufferComponent', 'extinctionProfile', 'spectrum', 'solution', 'solutionBuffer' ) as $t )
    assert_eq( $cat[ $t ], $after[ $t ], "$t untouched" );
  assert_eq( array_slice( $cat['buffer'], 1 ), array_slice( $after['buffer'], 1 ), 'other buffers untouched' );
  assert_eq( 1, count( bs_obs( "tbl = 'buffer'" ) ), 'root written once by the edit' );
  $log = array_map( function ( $r ) { return $r['tbl'] . $r['op']; }, bs_obs() );
  assert_eq( array( 'bufferU', 'operationRecordU' ), array_slice( $log, -2 ), 'the root is the last aggregate write' );
}

function test_bs_clear_a_property_and_remove_every_component()
{
  bs_seed();
  $db  = bs_connect();
  $row = bs_save( $db, 'alice', uuid(), bs_rev( 1 ), bs_edit_body( bs_ids()['B1'], array( 'ph' => null, 'compressibility' => null ),
           array( 'remove' => array( 1, 2 ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $b = bs_buffer( bs_ids()['B1'] );
  assert_eq( null, $b['buffer']['pH'], 'pH cleared' );
  assert_eq( null, $b['buffer']['compressibility'], 'compressibility cleared' );
  assert_f32( '1.02', $b['buffer']['v_e'], 'untouched property kept' );
  assert_eq( array(), $b['links'], 'every link removed' );
  assert_eq( 1, bs_count( 'SELECT COUNT(*) FROM buffer WHERE bufferID = 1' ), 'the buffer remains' );
  assert_eq( 1, bs_count( 'SELECT COUNT(*) FROM bufferPerson WHERE bufferID = 1' ), 'and its owner link' );
  assert_eq( 4, bs_count( 'SELECT COUNT(*) FROM bufferComponent' ), 'components are not deleted' );
}

function test_bs_remove_exactly_one_child_and_reopen()
{
  bs_seed();
  $db = bs_connect();
  $g  = uuid();
  $c  = bs_save( $db, 'alice', uuid(), null, bs_create_body( $g, array( 'components' => (object) array( 'upsert' => array( bs_up( 1, '1' ), bs_up( 2, '2' ), bs_up( 3, '3' ) ) ) ) ) );
  $e  = bs_save( $db, 'alice', uuid(), $c['revision'], bs_edit_body( $g, array(), array( 'remove' => array( 2 ) ) ) );
  assert_eq( 'SAVED', $e['outcome'], 'remove outcome' );
  $b = bs_buffer( $g );
  assert_eq( array( 1, 3 ), array_map( 'intval', array_column( $b['links'], 'bufferComponentID' ) ), 'only the removed link is gone' );
  assert_f32( '3', $b['links'][1]['conc_e'], 'the other concentrations are as saved' );
  // Reopen with a second, independent connection and a replacement of one concentration
  $r = bs_save( bs_connect(), 'alice', uuid(), $e['revision'], bs_edit_body( $g, array(), array( 'upsert' => array( bs_up( 1, '9' ) ) ) ) );
  assert_eq( 'SAVED', $r['outcome'], 'reopen and save' );
  assert_f32( '9', bs_buffer( $g )['links'][0]['conc_e'], 'concentration replaced' );
}

function test_bs_a_spectrum_survives_an_unrelated_edit()
{
  bs_seed();
  $db     = bs_connect();
  $reader = bs_connect( 'reader' );
  $prof   = q( $reader, 'SELECT * FROM extinctionProfile ORDER BY profileID' );
  $spec   = q( $reader, 'SELECT * FROM spectrum ORDER BY spectrumID' );
  $links  = q( $reader, 'SELECT *, concentration + 0e0 AS e FROM bufferLink WHERE bufferID = 1 ORDER BY bufferComponentID' );
  assert_f32( '0.12345679', $links[1]['e'], 'the seeded concentration is a FLOAT six digits cannot round-trip' );
  bs_clear_obs();
  $row = bs_save( $db, 'alice', uuid(), bs_rev( 1 ), bs_edit_body( bs_ids()['B1'], array( 'description' => 'renamed' ), array() ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $reader->query( 'COMMIT' );
  assert_eq( $prof, q( $reader, 'SELECT * FROM extinctionProfile ORDER BY profileID' ), 'extinction profile byte for byte' );
  assert_eq( $spec, q( $reader, 'SELECT * FROM spectrum ORDER BY spectrumID' ), 'spectrum byte for byte' );
  assert_eq( $links, q( $reader, 'SELECT *, concentration + 0e0 AS e FROM bufferLink WHERE bufferID = 1 ORDER BY bufferComponentID' ), 'links byte for byte' );
  assert_eq( 0, count( bs_obs( "tbl IN ( 'extinctionProfile', 'bufferLink' )" ) ), 'no write to the profile or the links in the log' );
  assert_eq( 'renamed', q1( $reader, 'SELECT description FROM buffer WHERE bufferID = 1' ), 'description changed' );
}

function test_bs_an_edit_that_repeats_stored_values_rewrites_no_child_but_advances_the_revision()
{
  bs_seed();
  $db  = bs_connect();
  $rev = bs_rev( 1 );
  bs_clear_obs();
  $row = bs_save( $db, 'alice', uuid(), $rev, bs_edit_body( bs_ids()['B1'], array( 'description' => 'Alice B1' ),
           array( 'upsert' => array( bs_up( 1, '10' ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( 0, count( bs_obs( "tbl = 'bufferLink'" ) ), 'an unchanged concentration writes no link' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );
  // The stored 0.12345679 is not rewritten by the same value either
  $row2 = bs_save( $db, 'alice', uuid(), $row['revision'], bs_edit_body( bs_ids()['B1'], array(), array( 'upsert' => array( bs_up( 2, '0.12345679' ) ) ) ) );
  assert_eq( 'SAVED', $row2['outcome'], 'same value upsert' );
  assert_eq( 0, count( bs_obs( "tbl = 'bufferLink'" ) ), 'still no link write' );
  // An edit that carries nothing is refused
  assert_eq( 'INVALID_PAYLOAD', bs_save( $db, 'alice', uuid(), $row2['revision'], bs_edit_body( bs_ids()['B1'], array(), array() ) )['outcome'], 'empty edit' );
}

function test_bs_manual_and_legacy_marker()
{
  bs_seed();
  $db = bs_connect();
  $g  = uuid();
  $r  = bs_save( $db, 'alice', uuid(), null, bs_create_body( $g, array( 'fields' => (object) bs_fields( array( 'manual' => 1, 'density' => '1.234567', 'viscosity' => '0.98765' ) ) ) ) );
  assert_eq( 'SAVED', $r['outcome'], 'manual create' );
  $b = bs_buffer( $g );
  assert_eq( 1, (int) $b['buffer']['manual'], 'manual stored as given' );
  assert_f32( '1.234567', $b['buffer']['d_e'], 'manual density stored as given' );
  $before = bs_state();
  assert_eq( 'INVALID_PAYLOAD', bs_save( $db, 'alice', uuid(), $r['revision'], bs_edit_body( $g, array( 'description' => 'Tris  [M]' ), array() ) )['outcome'], 'legacy marker refused' );
  assert_eq( $before, bs_state(), 'state unchanged' );
}

// ---------------------------------------------------------------------------------------------
// Failure at every write boundary leaves the previous aggregate
// ---------------------------------------------------------------------------------------------

function test_bs_failure_after_the_root_and_after_each_child_write()
{
  $ids = bs_ids();
  $create = array( array( 'operationRecord', 1 ), array( 'buffer', 1 ), array( 'bufferPerson', 1 ), array( 'bufferLink', 1 ),
                   array( 'bufferLink', 2 ), array( 'buffer', 2 ), array( 'operationRecord', 2 ) );
  $edit   = array( array( 'operationRecord', 1 ), array( 'bufferPerson', 1 ), array( 'bufferLink', 1 ), array( 'bufferLink', 2 ),
                   array( 'bufferLink', 3 ), array( 'buffer', 1 ), array( 'operationRecord', 2 ) );
  foreach ( array( 'create' => $create, 'edit' => $edit ) as $mode => $points )
    foreach ( $points as $pt )
    {
      list( $tbl, $n ) = $pt;
      bs_seed();
      $db   = bs_connect();
      $rev  = bs_rev( 1 );
      $body = $mode === 'create' ? bs_create_body( uuid() )
            : bs_edit_body( $ids['B1'], array( 'description' => 'replaced', 'private' => 1 ),
                            array( 'remove' => array( 2 ), 'upsert' => array( bs_up( 1, '99' ), bs_up( 3, '1.5' ) ) ) );
      $before = bs_state();
      bs_arm( $tbl, $n );
      $row = bs_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$mode failing write $n on $tbl: outcome" );
      assert_eq( null, $row['buffer_id'], "$mode $tbl#$n no identity" );
      assert_eq( $before, bs_state(), "$mode $tbl#$n: the complete previous aggregate, no revision, no operation record" );
      assert_true( count( bs_obs( "tbl = '$tbl'" ) ) >= $n, "$mode $tbl#$n: the observation log shows the writes that happened" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$mode $tbl#$n: no transaction left open" );
      bs_disarm();
      assert_eq( 'SAVED', bs_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body )['outcome'], "$mode $tbl#$n: a clean retry saves" );
    }
}

function test_bs_an_observer_sees_only_complete_states_during_the_save()
{
  bs_seed();
  $db     = bs_connect();
  $obs    = bs_connect( 'reader' );
  $guid   = uuid();
  $before = bs_state();
  bs_arm( 'bufferLink', 1, 'sleep', 3 );
  bs_async( $db, bs_save_sql( $db, 'alice', uuid(), null, bs_create_body( $guid ) ) );
  // The observation table is MyISAM and locked by the open statement, so wait on the sleeping session instead
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    usleep( 100000 );
    $root   = bs_connect( 'root' );
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep' AND db = '" . bs_name() . "'" );
    $root->close();
  }
  assert_true( $asleep >= 1, 'the save is asleep inside its first link write' );
  assert_eq( $before, bs_state( $obs ), 'during the open transaction the observer sees the previous state only' );
  assert_eq( 'SAVED', bs_reap( $db )[0]['outcome'], 'save finishes' );
  bs_disarm();
  assert_eq( 2, count( bs_buffer( $guid )['links'] ), 'the committed state is complete' );
}

// ---------------------------------------------------------------------------------------------
// Retry, conflict, races
// ---------------------------------------------------------------------------------------------

function test_bs_retry_with_the_same_key_commits_once()
{
  bs_seed();
  $db   = bs_connect();
  $key  = uuid();
  $body = bs_create_body( uuid() );
  $one  = bs_save( $db, 'alice', $key, null, $body );
  assert_eq( 'SAVED', $one['outcome'] );
  $state = bs_state();
  $two   = bs_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $two['outcome'], 'retry outcome' );
  assert_eq( array( $one['buffer_id'], $one['buffer_guid'], $one['revision'] ), array( $two['buffer_id'], $two['buffer_guid'], $two['revision'] ), 'original result' );
  assert_eq( $state, bs_state(), 'no new rows' );
  // After an edit moved the revision on, the retry still returns the original receipt
  bs_save( $db, 'alice', uuid(), $one['revision'], bs_edit_body( $body['buffer_guid'], array( 'description' => 'later' ), array() ) );
  $three = bs_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $three['outcome'], 'late retry' );
  assert_eq( (int) $one['revision'], (int) $three['revision'], 'the original revision' );
  // Present authority is checked first: another person with the same key gets a conflict, and a revoked owner is refused
  assert_eq( 'KEY_CONFLICT', bs_save( $db, 'carol', $key, null, $body )['outcome'], 'another person cannot replay the key' );
  $root = bs_connect( 'root' );
  $root->query( "UPDATE bufferPerson SET personID = 3 WHERE bufferID = {$one['buffer_id']}" );
  assert_eq( 'NOT_PERMITTED', bs_save( $db, 'alice', $key, null, $body )['outcome'], 'a retry after the authority is gone is refused' );
}

function test_bs_same_key_with_changed_contents_conflicts()
{
  bs_seed();
  $db   = bs_connect();
  $key  = uuid();
  $body = bs_create_body( uuid() );
  $one  = bs_save( $db, 'alice', $key, null, $body );
  $cases = array(
    'changed field'     => array( null, array_merge( $body, array( 'fields' => (object) bs_fields( array( 'description' => 'other' ) ) ) ) ),
    'changed property'  => array( null, array_merge( $body, array( 'fields' => (object) bs_fields( array( 'ph' => '7.5' ) ) ) ) ),
    'changed target'    => array( null, array_merge( $body, array( 'buffer_guid' => uuid() ) ) ),
    'changed amount'    => array( null, array_merge( $body, array( 'components' => (object) array( 'upsert' => array( bs_up( 1, '21' ), bs_up( 2, '0.5' ) ) ) ) ) ),
    'changed component' => array( null, array_merge( $body, array( 'components' => (object) array( 'upsert' => array( bs_up( 1, '20' ), bs_up( 3, '0.5' ) ) ) ) ) ),
  );
  $mid = bs_state();
  foreach ( $cases as $label => $c )
    assert_eq( 'KEY_CONFLICT', bs_save( $db, 'alice', $key, $c[0], $c[1] )['outcome'], $label );
  $ekey  = uuid();
  $ebody = bs_edit_body( $body['buffer_guid'], array( 'description' => 'e' ), array() );
  $e     = bs_save( $db, 'alice', $ekey, $one['revision'], $ebody );
  assert_eq( 'SAVED', $e['outcome'] );
  $after = bs_state();
  assert_eq( 'KEY_CONFLICT', bs_save( $db, 'alice', $ekey, $e['revision'], $ebody )['outcome'], 'changed expected revision' );
  assert_eq( $after, bs_state(), 'state unchanged by the conflicts' );
  assert_true( $mid !== $after, 'the edit changed state' );
}

// The MyISAM observation tables take table locks for a whole statement, so a statement that waits on a
// row lock while it fires a trigger would hold them against the other session. The claim INSERT is such a
// statement, so the races run without the operationRecord insert trigger.
function bs_without_claim_trigger( callable $fn )
{
  $root = bs_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS bs_ai_operationRecord' );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER bs_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL bs_hook( 'operationRecord', 'I' )" );
  }
}

function test_bs_concurrent_identical_requests_commit_once()
{
  bs_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      bs_seed();
      $a    = bs_connect();
      $b    = bs_connect();
      $key  = uuid();
      $sql  = bs_save_sql( $a, 'alice', $key, null, bs_create_body( uuid() ) );
      bs_async( $a, $sql );
      bs_async( $b, $sql );
      $ra = bs_reap( $a )[0];
      $rb = bs_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( array( $ra['buffer_id'], $ra['buffer_guid'], $ra['revision'] ), array( $rb['buffer_id'], $rb['buffer_guid'], $rb['revision'] ), "round $round same identity and revision" );
      assert_eq( 4, bs_count( 'SELECT COUNT(*) FROM buffer' ), "round $round one new buffer" );
      assert_eq( 1, bs_count( 'SELECT COUNT(*) FROM operationRecord' ), "round $round one record" );
    }
  } );
}

function test_bs_racing_edits_from_one_revision_commit_one()
{
  bs_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      bs_seed();
      $g   = uuid();
      $new = bs_save( bs_connect(), 'alice', uuid(), null, bs_create_body( $g ) );
      $a   = bs_connect();
      $b   = bs_connect();
      $ea  = bs_edit_body( $g, array( 'description' => 'from A' ), array( 'upsert' => array( bs_up( 1, '7' ) ) ) );
      $eb  = bs_edit_body( $g, array( 'ph' => '6.5' ), array( 'remove' => array( 2 ) ) );
      bs_async( $a, bs_save_sql( $a, 'alice', uuid(), $new['revision'], $ea ) );
      bs_async( $b, bs_save_sql( $b, 'alice', uuid(), $new['revision'], $eb ) );
      $ra = bs_reap( $a )[0];
      $rb = bs_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
      $s = bs_buffer( $g );
      if ( $ra['outcome'] === 'SAVED' )
      {
        assert_eq( 'from A', $s['buffer']['description'], 'winner A description' );
        assert_f32( '7.4', $s['buffer']['ph_e'], 'loser B pH not applied' );
        assert_eq( array( 1, 2 ), array_map( 'intval', array_column( $s['links'], 'bufferComponentID' ) ), 'loser B removal not applied' );
        assert_f32( '7', $s['links'][0]['conc_e'], 'winner A concentration' );
      }
      else
      {
        assert_eq( 'Buf new', $s['buffer']['description'], 'loser A description not applied' );
        assert_f32( '6.5', $s['buffer']['ph_e'], 'winner B pH' );
        assert_eq( array( 1 ), array_map( 'intval', array_column( $s['links'], 'bufferComponentID' ) ), 'winner B removal' );
        assert_f32( '20', $s['links'][0]['conc_e'], 'loser A concentration not applied' );
      }
      $win = $ra['outcome'] === 'SAVED' ? $ra : $rb;
      assert_eq( (int) $win['revision'], (int) $s['buffer']['rowVersion'], 'winner revision is stored' );
    }
  } );
}

// A copy of the SQL with the buffer lock removed must lose an update: the racing test above can fail.
function test_bs_negative_control_without_the_buffer_lock_both_racing_edits_commit()
{
  $src = cfg( 'sqldir' );
  $tmp = sys_get_temp_dir() . '/us3_bs_nolock_' . getmypid();
  mkdir( $tmp );
  foreach ( array_merge( glob( "$src/*.sql" ), glob( "$src/*.tsv" ) ) as $f )
    copy( $f, "$tmp/" . basename( $f ) );
  $sql = file_get_contents( "$tmp/us3_buffer_save_procs.sql" );
  $needle = "FROM   buffer WHERE bufferID = l_buffer_id AND bufferGUID = l_buffer_guid FOR UPDATE;";
  assert_true( strpos( $sql, $needle ) !== false, 'the lock statement is where the control expects it' );
  file_put_contents( "$tmp/us3_buffer_save_procs.sql", str_replace( $needle, "FROM   buffer WHERE bufferID = l_buffer_id AND bufferGUID = l_buffer_guid;", $sql ) );

  $name = cfg( 'db' ) . '_bsnl';
  load_instance( $name, null, $tmp );
  $root = connect( 'root' );
  $root->select_db( $name );
  bs_insert_people( $root );
  $ids = bs_ids();
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description, pH ) VALUES ( 1, '{$ids['B1']}', 'B1', 7 )" );
  $root->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 1, 2, 0 )' );
  $both = 0;
  for ( $round = 0; $round < 10 && $both === 0; $round++ )
  {
    $rev = (int) q1( $root, 'SELECT rowVersion FROM buffer WHERE bufferID = 1' );
    $a   = bs_connect( 'root', $name );
    $b   = bs_connect( 'root', $name );
    bs_async( $a, bs_save_sql( $a, 'alice', uuid(), $rev, bs_edit_body( $ids['B1'], array( 'description' => "A$round" ), array() ) ) );
    bs_async( $b, bs_save_sql( $b, 'alice', uuid(), $rev, bs_edit_body( $ids['B1'], array( 'ph' => '6.5' ), array() ) ) );
    $o = array( bs_reap( $a )[0]['outcome'], bs_reap( $b )[0]['outcome'] );
    if ( $o === array( 'SAVED', 'SAVED' ) )
      $both++;
  }
  $root->query( "DROP DATABASE `$name`" );
  foreach ( glob( "$tmp/*" ) as $f )
    unlink( $f );
  rmdir( $tmp );
  assert_true( $both > 0, 'without the lock both edits from one revision committed in some round (lost update)' );
}

// ---------------------------------------------------------------------------------------------
// Authority
// ---------------------------------------------------------------------------------------------

function test_bs_authority_is_enforced_and_refusals_change_nothing()
{
  bs_seed();
  $db  = bs_connect();
  $ids = bs_ids();
  $rev = bs_rev( 1 );
  $cases = array(
    'carol edits alice\'s public buffer' => array( 'carol', $rev, bs_body( 'edit', $ids['B1'], 2, array( 'description' => 'hijack' ), array() ), 'NOT_PERMITTED' ),
    'carol edits alice\'s private buffer' => array( 'carol', bs_rev( 2 ), bs_body( 'edit', $ids['B2'], 2, array( 'description' => 'hijack' ), array() ), 'NOT_PERMITTED' ),
    'carol removes a link of alice\'s'  => array( 'carol', $rev, bs_body( 'edit', $ids['B1'], 2, array(), array( 'remove' => array( 1 ) ) ), 'NOT_PERMITTED' ),
    'alice edits carol\'s buffer'      => array( 'alice', bs_rev( 3 ), bs_body( 'edit', $ids['B3'], 3, array( 'description' => 'x' ), array() ), 'NOT_PERMITTED' ),
    'level 0 person creates'           => array( 'zero', null, bs_body( 'create', uuid(), 5, bs_fields(), array() ), 'NOT_PERMITTED' ),
    'alice makes the owner carol'      => array( 'alice', $rev, bs_body( 'edit', $ids['B1'], 3, array( 'description' => 'x' ), array() ), 'INVALID_PAYLOAD' ),
  );
  foreach ( $cases as $label => $c )
  {
    $before = bs_state();
    assert_eq( $c[3], bs_save( $db, $c[0], uuid(), $c[1], $c[2] )['outcome'], $label );
    assert_eq( $before, bs_state(), "$label: durable state unchanged" );
  }
  // An administrator may edit another investigator's buffer, and create for one
  $a = bs_save( $db, 'admin', uuid(), bs_rev( 3 ), bs_body( 'edit', $ids['B3'], 3, array( 'description' => 'by admin' ), array() ) );
  assert_eq( 'SAVED', $a['outcome'], 'admin edits carol\'s buffer' );
  assert_eq( 'SAVED', bs_save( $db, 'admin', uuid(), null, bs_body( 'create', uuid(), 3, bs_fields(), array() ) )['outcome'], 'admin creates for carol' );
  // Carol saves her own, and as new_buffer allows, one owned by alice
  assert_eq( 'SAVED', bs_save( $db, 'carol', uuid(), null, bs_body( 'create', uuid(), 3, bs_fields(), array() ) )['outcome'], 'carol creates her own' );
  $g = uuid();
  assert_eq( 'SAVED', bs_save( $db, 'carol', uuid(), null, bs_create_body( $g ) )['outcome'], 'carol creates for alice' );
  assert_eq( array( array( 'personID' => 2, 'private' => 1 ) ), bs_buffer( $g )['person'], 'the buffer is alice\'s' );
  assert_eq( 3, (int) bs_count( "SELECT personID FROM bufferPerson WHERE bufferID = 3" ), 'owner of B3 unchanged by the admin edit' );
}

function test_bs_a_wrong_credential_and_an_unsupported_version_are_refused_before_any_work()
{
  bs_seed();
  $db     = bs_connect();
  $before = bs_state();
  $p      = bs_people()['alice'];
  $sets   = multi( $db, 'CALL save_buffer( ' . sql_literal( $db, $p[0] ) . ", 'wrong', 1, '" . uuid() . "', NULL, " . sql_literal( $db, bs_json( bs_create_body( uuid() ) ) ) . ' )' );
  assert_eq( 'NOT_PERMITTED', $sets[0][0]['outcome'], 'wrong credential' );
  // An unsupported version is refused before replay or mutation, even for a key that already committed
  $key  = uuid();
  $body = bs_create_body( uuid() );
  assert_eq( 'SAVED', bs_save( $db, 'alice', $key, null, $body )['outcome'] );
  $state = bs_state();
  foreach ( array( 0, 2, 99 ) as $v )
    assert_eq( 'INCOMPATIBLE_CONTRACT', bs_save( $db, 'alice', $key, null, $body, $v )['outcome'], "version $v" );
  assert_eq( 'INCOMPATIBLE_CONTRACT', bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 2 )['outcome'], 'version 2 on a new key' );
  assert_eq( $state, bs_state(), 'no mutation and no replay by an unsupported version' );
  assert_true( $before !== $state, 'sanity' );
  // Capabilities
  $caps = bs_call( $db, 'buffer_save_capabilities', 'alice', array() )[0];
  assert_eq( array( array( 'OK', 'save_buffer', 1 ), array( 'OK', 'save_buffer_in_import', 1 ) ),
             array_map( function ( $r ) { return array( $r['outcome'], $r['operation'], (int) $r['contract_version'] ); }, $caps ), 'supported pairs' );
  $p = bs_people()['alice'];
  $bad = multi( $db, 'CALL buffer_save_capabilities( ' . sql_literal( $db, $p[0] ) . ", 'wrong' )" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'capabilities refuse a bad credential' );
}

// ---------------------------------------------------------------------------------------------
// Grants
// ---------------------------------------------------------------------------------------------

function test_bs_the_execute_only_account_saves_and_cannot_write_directly()
{
  bs_seed();
  $db = bs_connect();
  $g  = uuid();
  $c  = bs_save( $db, 'alice', uuid(), null, bs_create_body( $g ) );
  assert_eq( 'SAVED', $c['outcome'], 'create under the allowlist' );
  assert_eq( 'SAVED', bs_save( $db, 'alice', uuid(), $c['revision'], bs_edit_body( $g, array( 'ph' => '7.0' ), array() ) )['outcome'], 'edit under the allowlist' );

  $before = bs_state();
  foreach ( array( 'INSERT INTO buffer ( bufferGUID ) VALUES ( UUID() )', 'UPDATE buffer SET description = \'x\'', 'DELETE FROM buffer',
                   'INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( 2, 1, 1 )', 'UPDATE bufferLink SET concentration = 9',
                   'DELETE FROM bufferLink', 'DELETE FROM bufferComponent', 'UPDATE bufferPerson SET private = 0',
                   'DELETE FROM extinctionProfile', 'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, bs_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  $legacy = array( 'new_buffer' => array( uuid(), 'x', 0, 7, 1, 1, 0, 1, 2 ), 'update_buffer' => array( 1, 'x', 0, 7, 1, 1, 0, 1 ),
                   'add_buffer_component' => array( 1, 3, 1 ), 'delete_buffer_components' => array( 1 ),
                   'create_buffer_component' => array( uuid(), 'x', 'mM', '', 0, '', '' ) );
  foreach ( $legacy as $proc => $args )
    assert_eq( 1370, bs_error_code( function () use ( $db, $proc, $args ) { bs_call( $db, $proc, 'alice', $args ); } ), "$proc is refused (routine permission denied)" );
  assert_eq( 1370, bs_error_code( function () use ( $db ) {
    bs_call( $db, 'buffer_save_core', 'alice', array( 'standalone', 1, uuid(), null, bs_json( bs_create_body( uuid() ) ) ) ); } ), 'the shared body is not callable' );
  assert_eq( $before, bs_state(), 'refused calls changed nothing' );
  // The allowlisted delete still refuses a buffer a solution uses
  assert_eq( 516, (int) bs_call( $db, 'delete_buffer', 'alice', array( 2 ) )[0][0]['status'], 'delete_buffer: BUFFER_IN_USE' );
  // The shipped desktop principal can still call the legacy mutators (pre-cutover state)
  $legacyDb = bs_connect( 'legacy' );
  assert_eq( 0, bs_legacy( $legacyDb, 'add_buffer_component', array( 1, 3, 1 ) ), 'the legacy account can still call the mutators' );
}

// ---------------------------------------------------------------------------------------------
// In-use rules and the lock order shared with the solution save
// ---------------------------------------------------------------------------------------------

function test_bs_a_buffer_used_by_a_solution_can_be_edited_but_not_deleted()
{
  bs_seed();
  $db     = bs_connect();
  $before = bs_state();
  assert_eq( 516, (int) bs_call( $db, 'delete_buffer', 'alice', array( 2 ) )[0][0]['status'], 'delete refused while a solution uses it' );
  assert_eq( $before, bs_state(), 'delete changed nothing' );
  $row = bs_save( $db, 'alice', uuid(), bs_rev( 2 ), bs_edit_body( bs_ids()['B2'], array( 'description' => 'edited in use' ), array( 'upsert' => array( bs_up( 4, '3' ) ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'the edit saves' );
  $after = bs_state();
  assert_eq( $before['solution'], $after['solution'], 'the solution row is untouched' );
  assert_eq( $before['solutionBuffer'], $after['solutionBuffer'], 'its buffer link is untouched' );
  assert_eq( 2, bs_count( 'SELECT COUNT(*) FROM bufferLink WHERE bufferID = 2' ), 'the buffer holds its new recipe' );
}

function test_bs_a_buffer_edit_and_a_solution_save_on_the_same_buffer_do_not_deadlock()
{
  bs_without_claim_trigger( function () {
    $ids = bs_ids();
    for ( $round = 0; $round < 8; $round++ )
    {
      bs_seed();
      $a   = bs_connect();
      $b   = bs_connect();
      $sol = array( 'intent' => 'create', 'solution_guid' => uuid(), 'owner_id' => 2,
                    'fields' => (object) array( 'description' => 'S-new', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' ),
                    'constituents' => (object) array( 'buffer_guid' => $ids['B1'], 'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '0.5' ) ) ) );
      bs_async( $a, bs_save_sql( $a, 'alice', uuid(), bs_rev( 1 ), bs_edit_body( $ids['B1'], array( 'description' => "r$round" ), array( 'upsert' => array( bs_up( 3, '1' ) ) ) ) ) );
      $p = bs_people()['alice'];
      bs_async( $b, 'CALL save_solution(' . implode( ', ', array_map( function ( $v ) use ( $b ) { return sql_literal( $b, $v ); },
                  array( $p[0], $p[1], 1, uuid(), null, bs_json( $sol ) ) ) ) . ')' );
      $ra = bs_reap( $a )[0];
      $rb = bs_reap( $b )[0];
      assert_eq( array( 'SAVED', 'SAVED' ), array( $ra['outcome'], $rb['outcome'] ), "round $round: both complete, no deadlock" );
    }
  } );
}

// ---------------------------------------------------------------------------------------------
// Transaction mode and composition with an outer unit of work
// ---------------------------------------------------------------------------------------------

function test_bs_the_standalone_entry_refuses_an_active_transaction()
{
  bs_seed();
  $db = bs_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) bs_call( $db, 'delete_buffer', 'alice', array( 1 ) )[0][0]['status'], 'an earlier write in the caller\'s transaction' );
  $before = bs_state();
  $row = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ) );
  assert_eq( 'TRANSACTION_ACTIVE', $row['outcome'], 'standalone refused before any write' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction was not ended' );
  $db->query( 'ROLLBACK' );
  assert_eq( 1, bs_count( 'SELECT COUNT(*) FROM buffer WHERE bufferID = 1' ), 'the earlier write could still be rolled back' );
  assert_eq( 0, bs_count( 'SELECT COUNT(*) FROM operationRecord' ), 'no operation record' );
  $row = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 1, 'save_buffer_in_import' );
  assert_eq( 'TRANSACTION_REQUIRED', $row['outcome'], 'import refused without a transaction' );
  assert_eq( 3, bs_count( 'SELECT COUNT(*) FROM buffer' ), 'still the three seed buffers' );
  $db->query( 'SET autocommit = 0' );
  assert_eq( 'SAVED', bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ) )['outcome'], 'autocommit off, no active transaction' );
  $db->query( 'SET autocommit = 1' );
  assert_eq( 4, bs_count( 'SELECT COUNT(*) FROM buffer' ), 'and it committed' );
}

function test_bs_an_import_save_rolls_back_with_its_parent()
{
  bs_seed();
  $db     = bs_connect();
  $f      = bs_connect( 'fixture' );
  $before = bs_state();
  $db->query( 'SET @US3_COORDINATED = 1' );
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) bs_call( $db, 'delete_buffer', 'alice', array( 1 ) )[0][0]['status'], 'an unrelated write in the outer action' );
  $row = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 1, 'save_buffer_in_import' );
  assert_eq( 'SAVED', $row['outcome'], 'the import entry saves' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'it left the transaction open' );
  assert_eq( $before, bs_state(), 'nothing is visible before the outer commit' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, bs_state(), 'the buffer, links, record, revision and the unrelated write are all gone' );

  // A failing child inside the import entry undoes only its own writes; the caller then rolls back the rest
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) bs_call( $db, 'delete_buffer', 'alice', array( 1 ) )[0][0]['status'], 'unrelated write again' );
  bs_arm( 'bufferLink', 2 );
  $fail = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 1, 'save_buffer_in_import' );
  assert_eq( 'WRITE_FAILED', $fail['outcome'], 'child failure' );
  bs_disarm();
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, bs_state(), 'the outer rollback removes everything' );

  // And commit keeps it
  $db->query( 'START TRANSACTION' );
  $ok = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 1, 'save_buffer_in_import' );
  assert_eq( 'SAVED', $ok['outcome'] );
  $db->query( 'COMMIT' );
  assert_eq( 4, bs_count( 'SELECT COUNT(*) FROM buffer' ), 'committed by the caller' );
}

function test_bs_every_write_is_attributed_to_the_verified_person()
{
  bs_seed();
  $db   = bs_connect();
  $conn = (int) q1( $db, 'SELECT CONNECTION_ID()' );
  $expected = array( array( 'operationRecord', 'I', 'claim' ), array( 'buffer', 'I', 'create_root' ), array( 'bufferPerson', 'I', 'link_owner' ),
                     array( 'bufferLink', 'I', 'upsert_links' ), array( 'bufferLink', 'I', 'upsert_links' ),
                     array( 'buffer', 'U', 'touch_root' ), array( 'operationRecord', 'U', 'record' ) );
  $seq = function () { $r = bs_obs(); return $r ? (int) end( $r )['seq'] : 0; };
  $check = function ( $label, $actor, $from ) use ( $conn, $expected ) {
    $rows = bs_obs( "seq > $from" );
    assert_eq( $expected, array_map( function ( $r ) { return array( $r['tbl'], $r['op'], $r['stage'] ); }, $rows ), "$label: the write set is exactly the expected one" );
    foreach ( $rows as $r )
    {
      assert_eq( $actor, (int) $r['actor'], "$label: {$r['tbl']} {$r['op']} carries the verified person" );
      assert_eq( $conn, (int) $r['conn_id'], "$label: the connection" );
      assert_eq( 'us3t_bs_app', $r['sql_login'], "$label: the SQL login is distinct from the person" );
    }
  };
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $from = $seq();
  $a    = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ) );
  assert_eq( 'SAVED', $a['outcome'] );
  $check( 'alice', 2, $from );

  $db->query( 'SET @US3_ACTING_ID = 2' );
  $from = $seq();
  $c    = bs_save( $db, 'carol', uuid(), null, bs_body( 'create', uuid(), 3, bs_fields(), array( 'upsert' => array( bs_up( 1, '1' ), bs_up( 2, '2' ) ) ) ) );
  assert_eq( 'SAVED', $c['outcome'], 'carol saves her own' );
  $check( 'carol', 3, $from );
  $reader = bs_connect( 'reader' );
  assert_eq( array( 2, 3 ), array( (int) q1( $reader, "SELECT rowUpdatedBy FROM buffer WHERE bufferID = {$a['buffer_id']}" ),
                                   (int) q1( $reader, "SELECT rowUpdatedBy FROM buffer WHERE bufferID = {$c['buffer_id']}" ) ), 'stored attribution follows the verified person' );

  $from = $seq();
  $db->query( 'START TRANSACTION' );
  $i = bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 1, 'save_buffer_in_import' );
  assert_eq( 'SAVED', $i['outcome'] );
  $db->query( 'ROLLBACK' );
  $check( 'alice in an import', 2, $from );
  assert_eq( 0, bs_count( "SELECT COUNT(*) FROM buffer WHERE bufferID = {$i['buffer_id']}" ), 'the rolled-back buffer is gone while its observation rows remain' );
  assert_eq( null, $db->query( 'SELECT @s1_verified_actor' )->fetch_row()[0], 'the mirror is cleared on exit' );
}

// ---------------------------------------------------------------------------------------------
// Invalid requests and typed refusals
// ---------------------------------------------------------------------------------------------

function test_bs_invalid_requests_are_refused_without_a_write()
{
  bs_seed();
  $db  = bs_connect();
  $ids = bs_ids();
  $rev = bs_rev( 1 );
  $mut = function ( $base, $fn ) { $b = $base; $fn( $b ); return $b; };
  $create = bs_create_body( uuid() );
  $edit   = bs_edit_body( $ids['B1'], array( 'description' => 'n' ), array() );
  $raw    = function ( $body, $from, $to ) { return str_replace( $from, $to, bs_json( $body ) ); };
  $fl = function ( $over ) { return (object) bs_fields( $over ); };
  $cm = function ( $c ) { return (object) $c; };
  $bad = array(
    'unknown top-level member'    => array( null, $mut( $create, function ( &$b ) { $b['extra'] = 1; } ) ),
    'missing member'              => array( null, $mut( $create, function ( &$b ) { unset( $b['fields'] ); } ) ),
    'unknown field'               => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'colour' => 'red' ) ); } ) ),
    'repeated field'              => array( null, $raw( $create, '"manual":0', '"manual":0,"manual":1' ) ),
    'create omits a field'        => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => 'x' ); } ) ),
    'unknown components member'   => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'colour' => 1 ) ); } ) ),
    'repeated upsert component'   => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( bs_up( 1, '1' ), bs_up( 1, '2' ) ) ) ); } ) ),
    'extra upsert member'         => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( array( 'component_id' => 1, 'concentration' => '1', 'unit' => 'M' ) ) ) ); } ) ),
    'create with remove'          => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'remove' => array( 1 ) ) ); } ) ),
    'concentration not text'      => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( array( 'component_id' => 1, 'concentration' => 0.5 ) ) ) ); } ) ),
    'concentration not decimal'   => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( bs_up( 1, '0x10' ) ) ) ); } ) ),
    'concentration negative'      => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( bs_up( 1, '-1' ) ) ) ); } ) ),
    'concentration beyond FLOAT'  => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( bs_up( 1, '1e99' ) ) ) ); } ) ),
    'component id as text'        => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( array( 'component_id' => '1', 'concentration' => '1' ) ) ) ); } ) ),
    'component id zero'           => array( null, $mut( $create, function ( &$b ) use ( $cm ) { $b['components'] = $cm( array( 'upsert' => array( bs_up( 0, '1' ) ) ) ); } ) ),
    'description empty'           => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'description' => '  ' ) ); } ) ),
    'description with marker'     => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'description' => 'Tris  [M]' ) ); } ) ),
    'ph beyond FLOAT'             => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'ph' => '1e39' ) ); } ) ),
    'density as number'           => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'density' => 1.005 ) ); } ) ),
    'viscosity not decimal'       => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'viscosity' => 'abc' ) ); } ) ),
    'compressibility too long'    => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'compressibility' => '0.' . str_repeat( '1', 45 ) ) ); } ) ),
    'manual as 2'                 => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'manual' => 2 ) ); } ) ),
    'private as text'             => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'private' => 'yes' ) ); } ) ),
    'bad intent'                  => array( null, $mut( $create, function ( &$b ) { $b['intent'] = 'update'; } ) ),
    'bad GUID'                    => array( null, $mut( $create, function ( &$b ) { $b['buffer_guid'] = 'not-a-guid'; } ) ),
    'owner as text'               => array( null, $mut( $create, function ( &$b ) { $b['owner_id'] = '2'; } ) ),
    'not JSON'                    => array( null, '{"intent":' ),
    'JSON array'                  => array( null, '[]' ),
    'create with a revision'      => array( 5, $create ),
    'edit without a revision'     => array( null, $edit ),
    'edit that changes nothing'   => array( $rev, bs_edit_body( $ids['B1'], array(), array() ) ),
    'edit upserts and removes one component' => array( $rev, bs_edit_body( $ids['B1'], array(), array( 'upsert' => array( bs_up( 1, '1' ) ), 'remove' => array( 1 ) ) ) ),
    'edit removes a component the buffer lacks' => array( $rev, bs_edit_body( $ids['B1'], array(), array( 'remove' => array( 3 ) ) ) ),
    'edit names another owner'    => array( $rev, bs_body( 'edit', $ids['B1'], 3, array( 'description' => 'x' ), array() ) ),
  );
  foreach ( $bad as $label => $c )
  {
    $before = bs_state();
    $row    = bs_save( $db, 'alice', uuid(), $c[0], $c[1] );
    assert_eq( 'INVALID_PAYLOAD', $row['outcome'], $label );
    assert_eq( $before, bs_state(), "$label: durable state unchanged" );
  }
  assert_eq( 'INVALID_PAYLOAD', bs_save( $db, 'alice', 'not-a-key', null, $create )['outcome'], 'bad request key' );

  $typed = array(
    'duplicate GUID on create'  => array( null, bs_create_body( $ids['B1'] ), 'DUPLICATE_GUID' ),
    'duplicate GUID by case'    => array( null, bs_create_body( strtoupper( $ids['B1'] ) ), 'DUPLICATE_GUID' ),
    'edit of a missing buffer'  => array( $rev, bs_edit_body( uuid(), array( 'description' => 'x' ), array() ), 'NOT_FOUND' ),
    'missing component'         => array( null, bs_create_body( uuid(), array( 'components' => (object) array( 'upsert' => array( bs_up( 99, '1' ) ) ) ) ), 'COMPONENT_NOT_FOUND' ),
    'missing component in edit' => array( $rev, bs_edit_body( $ids['B1'], array(), array( 'upsert' => array( bs_up( 99, '1' ) ) ) ), 'COMPONENT_NOT_FOUND' ),
    'stale revision'            => array( $rev - 1, bs_edit_body( $ids['B1'], array( 'description' => 'x' ), array() ), 'STALE_REVISION' ),
  );
  foreach ( $typed as $label => $c )
  {
    $before = bs_state();
    assert_eq( $c[2], bs_save( $db, 'alice', uuid(), $c[0], $c[1] )['outcome'], $label );
    assert_eq( $before, bs_state(), "$label: durable state unchanged" );
  }
  // A create with no components is allowed
  assert_eq( 'SAVED', bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid(), array( 'components' => (object) array() ) ) )['outcome'], 'a buffer without components' );
}

function test_bs_values_the_columns_accept_are_accepted()
{
  bs_seed();
  $db   = bs_connect();
  $long = str_repeat( 'x', 20000 );
  $cases = array(
    'long description'     => array( array( 'description' => $long ), array() ),
    'ph above 14'          => array( array( 'ph' => '14.5' ), array() ),
    'negative ph'          => array( array( 'ph' => '-2.5' ), array() ),
    'negative density'     => array( array( 'density' => '-1' ), array() ),
    'large viscosity'      => array( array( 'viscosity' => '5e9' ), array() ),
    'large compressibility' => array( array( 'compressibility' => '1e30' ), array() ),
    'large concentration'  => array( array(), array( 'upsert' => array( bs_up( 1, '5e9' ) ) ) ),
  );
  foreach ( $cases as $label => $c )
  {
    $g = uuid();
    $r = bs_save( $db, 'alice', uuid(), null, bs_create_body( $g, array( 'fields' => (object) bs_fields( $c[0] ),
           'components' => (object) ( $c[1] ?: array( 'upsert' => array( bs_up( 1, '1' ) ) ) ) ) ) );
    assert_eq( 'SAVED', $r['outcome'], $label );
    $b = bs_buffer( $g );
    if ( isset( $c[0]['description'] ) ) assert_eq( $long, $b['buffer']['description'], "$label stored" );
    if ( isset( $c[0]['ph'] ) )          assert_f32( $c[0]['ph'], $b['buffer']['ph_e'], "$label stored" );
    if ( isset( $c[0]['density'] ) )     assert_f32( $c[0]['density'], $b['buffer']['d_e'], "$label stored" );
    if ( isset( $c[0]['viscosity'] ) )   assert_f32( $c[0]['viscosity'], $b['buffer']['v_e'], "$label stored" );
    if ( isset( $c[0]['compressibility'] ) ) assert_f32( $c[0]['compressibility'], $b['buffer']['c_e'], "$label stored" );
    if ( $c[1] )                         assert_f32( '5e9', $b['links'][0]['conc_e'], "$label stored" );
  }
}

function test_bs_a_zero_concentration_is_kept()
{
  bs_seed();
  $db = bs_connect();
  $g  = uuid();
  $r  = bs_save( $db, 'alice', uuid(), null, bs_create_body( $g, array( 'components' => (object) array( 'upsert' => array( bs_up( 1, '0' ), bs_up( 2, '0.5' ) ) ) ) ) );
  assert_eq( 'SAVED', $r['outcome'] );
  assert_eq( array( 0.0, bs_f32( '0.5' ) ), array_map( function ( $l ) { return (float) $l['conc_e']; }, bs_buffer( $g )['links'] ), 'zero and positive stored' );
}

function test_bs_the_request_digest_does_not_depend_on_group_concat_max_len()
{
  bs_seed();
  $f = bs_connect( 'fixture' );
  $up = array();
  for ( $i = 10; $i < 40; $i++ )
  {
    $f->query( "INSERT INTO bufferComponent ( bufferComponentID, units, description ) VALUES ( $i, 'mM', 'x$i' )" );
    $up[] = bs_up( $i, '1' );
  }
  $db = bs_connect();
  $db->query( 'SET SESSION group_concat_max_len = 100' );
  $key  = uuid();
  $guid = uuid();
  $mk   = function ( $list ) use ( $guid ) { return bs_create_body( $guid, array( 'components' => (object) array( 'upsert' => $list ) ) ); };
  $one  = bs_save( $db, 'alice', $key, null, $mk( $up ) );
  assert_eq( 'SAVED', $one['outcome'], 'save' );
  $state = bs_state();
  $l2 = $up; $l2[29]['concentration'] = '2';
  assert_eq( 'KEY_CONFLICT', bs_save( $db, 'alice', $key, null, $mk( $l2 ) )['outcome'], 'a change in the last upsert entry is a conflict' );
  $l3 = $up; $l3[0]['concentration'] = '2';
  assert_eq( 'KEY_CONFLICT', bs_save( $db, 'alice', $key, null, $mk( $l3 ) )['outcome'], 'a change in the first entry is a conflict' );
  assert_eq( 'REPLAYED', bs_save( $db, 'alice', $key, null, $mk( $up ) )['outcome'], 'the original request still replays' );
  assert_eq( $state, bs_state(), 'stored state unchanged by the conflicts' );
  $rm    = array_map( function ( $a ) { return $a['component_id']; }, $up );
  $ekey  = uuid();
  $saved = bs_save( $db, 'alice', $ekey, $one['revision'], bs_edit_body( $guid, array(), array( 'remove' => array_slice( $rm, 0, 29 ) ) ) );
  assert_eq( 'SAVED', $saved['outcome'], 'edit removes 29' );
  assert_eq( 'KEY_CONFLICT', bs_save( $db, 'alice', $ekey, $one['revision'], bs_edit_body( $guid, array(), array( 'remove' => array_slice( $rm, 0, 28 ) ) ) )['outcome'], 'a shorter remove list is a conflict' );
}

// ---------------------------------------------------------------------------------------------
// A real deadlock inside an import ends the whole transaction
// ---------------------------------------------------------------------------------------------

function test_bs_a_deadlock_in_an_import_reports_transaction_lost_and_leaves_the_connection_clean()
{
  $ids = bs_ids();
  for ( $attempt = 0; $attempt < 6; $attempt++ )
  {
    bs_seed();
    $a = bs_connect();
    $x = bs_connect( 'fixture' );
    $a->query( 'SET @US3_COORDINATED = 7' );
    $a->query( 'SET @US3_ACTING_ID = 2' );
    $x->query( 'START TRANSACTION' );
    // Make X the heavier transaction, so InnoDB picks the importer as the victim; a MyISAM write counts too
    $x->query( "INSERT INTO bs_obs ( conn_id, sql_login, tbl, op ) VALUES ( 0, 'competitor', 'none', 'I' )" );
    $x->query( "UPDATE bufferComponent SET description = CONCAT( description, 'x' ) WHERE bufferComponentID = 2" );
    for ( $i = 0; $i < 200; $i++ )
      $x->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'weight$i' )" );

    $a->query( 'START TRANSACTION' );
    // The save locks buffer 1, then component 1, then waits for X on component 2
    bs_async( $a, bs_save_sql( $a, 'alice', uuid(), bs_rev( 1 ), bs_edit_body( $ids['B1'], array( 'description' => 'dl' ),
              array( 'upsert' => array( bs_up( 1, '3' ), bs_up( 2, '4' ) ) ) ), 'save_buffer_in_import' ) );
    usleep( 1000000 );
    $dead = false;
    try
    {
      $x->query( 'SELECT bufferID FROM buffer WHERE bufferID = 1 FOR UPDATE' );   // closes the cycle
    }
    catch ( mysqli_sql_exception $e )
    {
      $dead = true;
    }
    $rows = bs_reap( $a );
    $x->query( 'ROLLBACK' );
    if ( $dead || $rows[0]['outcome'] !== 'TRANSACTION_LOST' )
    {
      $why = ( $dead ? 'competitor was the victim' : 'importer outcome ' . $rows[0]['outcome'] );
      $a->query( 'ROLLBACK' );
      continue;
    }
    assert_eq( 'TRANSACTION_LOST', $rows[0]['outcome'], 'the importer is told its whole transaction is gone' );
    assert_eq( 0, (int) q1( $a, 'SELECT @@in_transaction' ), 'InnoDB ended the transaction' );
    assert_eq( 7, (int) q1( $a, 'SELECT @US3_COORDINATED' ), 'the coordination state is restored' );
    assert_eq( 2, (int) q1( $a, 'SELECT @US3_ACTING_ID' ), 'the acting person is restored' );
    assert_eq( null, q1( $a, 'SELECT @s1_verified_actor' ), 'the attribution mirror is cleared' );
    assert_eq( 1213, (int) q1( $a, 'SELECT @US3_LAST_ERRNO' ), 'the original deadlock error is kept' );
    assert_eq( 0, bs_count( 'SELECT COUNT(*) FROM operationRecord' ), 'nothing committed' );
    bs_clear_obs();
    $a->query( 'SET @US3_ACTING_ID = NULL' );
    $row = bs_save( $a, 'carol', uuid(), null, bs_body( 'create', uuid(), 3, bs_fields(), array( 'upsert' => array( bs_up( 1, '2' ) ) ) ) );
    assert_eq( 'SAVED', $row['outcome'], 'the next person saves on the same connection' );
    foreach ( bs_obs() as $o )
      assert_eq( 3, (int) $o['actor'], "{$o['tbl']} {$o['op']} carries the new person" );
    return;
  }
  throw new TestFailure( 'could not make the importer the deadlock victim in 6 attempts (last: ' . ( $why ?? '?' ) . ')' );
}

// ---------------------------------------------------------------------------------------------
// Create owner: the same decision as new_buffer, which only verifies the caller
// ---------------------------------------------------------------------------------------------

function test_bs_create_owner_decision_equals_new_buffer()
{
  bs_seed();
  $db     = bs_connect();
  $legacy = bs_connect( 'legacy' );
  list( $n, $accepted ) = compare_create_decisions( array( 'alice', 'carol', 'admin', 'zero' ), array( 2, 3, 4, 99 ),
    function ( $who, $owner ) use ( $legacy ) {
      return (int) bs_call( $legacy, 'new_buffer', $who, array( uuid(), 'Legacy', '4.5000e-06', '7.4000', '1.005000', '1.02000', 0, 1, $owner ) )[0][0]['status'];
    },
    function ( $who, $owner ) use ( $db ) {
      return bs_save( $db, $who, uuid(), null, bs_body( 'create', uuid(), $owner, bs_fields(), array() ) )['outcome'];
    } );
  assert_eq( 16, $n, 'the whole matrix ran' );
  assert_eq( 9, $accepted, 'three verified callers may create for each of the three people' );
}

// ---------------------------------------------------------------------------------------------
// Revision read: the value save_buffer expects, with the access of get_buffer_info
// ---------------------------------------------------------------------------------------------

function bs_revision_read( $db, $who, $id, $password = null )
{
  $p = bs_people()[ $who ];
  $sets = multi( $db, 'CALL get_buffer_revision( ' . sql_literal( $db, $p[0] ) . ', ' . sql_literal( $db, $password ?? $p[1] ) . ", $id )" );
  return $sets[0][0];
}

function test_bs_get_buffer_revision_follows_get_buffer_info_access()
{
  bs_seed();
  $db     = bs_connect();
  $legacy = bs_connect( 'legacy' );
  $n      = 0;
  // B1 is alice's public buffer, B2 her private one, B3 carol's private one, 99 does not exist
  foreach ( array( 'alice', 'carol', 'admin', 'zero' ) as $who )
    foreach ( array( 1, 2, 3 ) as $id )
    {
      // A refused private buffer can still report status 0, so a data set is what shows access
      $sets = bs_call( $legacy, 'get_buffer_info', $who, array( $id ) );
      $info = (int) $sets[0][0]['status'] === 0 && count( $sets ) > 1 ? 0 : 1;
      $row  = bs_revision_read( $db, $who, $id );
      assert_eq( $info === 0 ? 'OK' : 'NOT_PERMITTED', $row['outcome'], "$who reads buffer $id as get_buffer_info allows" );
      assert_eq( $info === 0 ? bs_rev( $id ) : null, $row['revision'] === null ? null : (int) $row['revision'], "$who reads buffer $id: the stored revision only when allowed" );
      $n++;
    }
  assert_eq( 12, $n, 'the whole matrix ran' );
  assert_eq( 'NOT_FOUND', bs_revision_read( $db, 'alice', 99 )['outcome'], 'no such buffer' );
  assert_eq( 'NOT_PERMITTED', bs_revision_read( $db, 'alice', 1, 'wrong' )['outcome'], 'bad credential' );
  assert_eq( 'NOT_PERMITTED', bs_revision_read( $db, 'alice', 99, 'wrong' )['outcome'], 'bad credential on a missing buffer' );
}

function test_bs_the_revision_read_is_the_revision_the_next_edit_expects()
{
  bs_seed();
  $db   = bs_connect();
  $ids  = bs_ids();
  $rev  = (int) bs_revision_read( $db, 'alice', 1 )['revision'];
  $edit = bs_save( $db, 'alice', uuid(), $rev, bs_edit_body( $ids['B1'], array( 'description' => 'first' ), array() ) );
  assert_eq( 'SAVED', $edit['outcome'], 'an edit at the read revision' );
  assert_eq( (int) $edit['revision'], (int) bs_revision_read( $db, 'alice', 1 )['revision'], 'the read after the save equals the save result' );
  $stale = bs_save( $db, 'alice', uuid(), $rev, bs_edit_body( $ids['B1'], array( 'description' => 'second' ), array() ) );
  assert_eq( 'STALE_REVISION', $stale['outcome'], 'the earlier revision is stale' );
  $again = (int) bs_revision_read( $db, 'alice', 1 )['revision'];
  assert_eq( 'SAVED', bs_save( $db, 'alice', uuid(), $again, bs_edit_body( $ids['B1'], array( 'description' => 'second' ), array() ) )['outcome'], 'an edit at the re-read revision' );
}
