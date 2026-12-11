<?php
// Atomic analyte save (save_analyte, save_analyte_in_import, analyte_save_capabilities).
// Run with: php tests/run.php an_
//
// The tests use their own database, loaded from this checkout plus tests/fixtures/analyte_hooks.sql
// (observation and failure injection, test only), and four logins: the application account (EXECUTE on
// the analyte allowlist only), an independent reader (SELECT only), a fixture account and the shipped
// desktop principal. Every assertion on durable state reads through the reader. Account and database
// names are unique to this file.

function an_name()
{
  return cfg( 'db' ) . '_an';
}

function an_logins()
{
  return array( 'app'     => array( 'us3t_an_app',     'an-app-pw' ),
                'reader'  => array( 'us3t_an_reader',  'an-reader-pw' ),
                'fixture' => array( 'us3t_an_fixture', 'an-fixture-pw' ),
                'legacy'  => array( 'us3t_an_legacy',  'an-legacy-pw' ) );
}

function an_allowlist()
{
  return array( 'validate_user', 'get_user_info', 'analyte_save_capabilities', 'save_analyte',
                'save_analyte_in_import', 'delete_analyte', 'save_solution', 'get_analyte_revision' );
}

function an_connect( $who = 'app', $name = null )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name ?: an_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = an_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, $name ?: an_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, level
function an_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
    'oper'  => array( '00000000-0000-4000-8000-000000000006', 'oper-pw', 6, 2 ),
  );
}

function an_insert_people( $root )
{
  foreach ( an_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
}

function an_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = an_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/analyte_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  an_insert_people( $root );
  foreach ( an_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . an_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . an_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . an_logins()['legacy'][0] . "'@'%'" );
  foreach ( an_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . an_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . an_name() . '`' );
    foreach ( an_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function an_ids()
{
  return array( 'A1' => '00000000-0000-4000-8000-0000000a0001', 'A2' => '00000000-0000-4000-8000-0000000a0002',
                'A3' => '00000000-0000-4000-8000-0000000a0003',
                'B1' => '00000000-0000-4000-8000-0000000c0001', 'S1' => '00000000-0000-4000-8000-0000000e0001' );
}

// Resets data to the seed. Alice owns A1 (a protein that solution S-1 uses) and A3 (a DNA analyte with a
// nucleotide record, an extinction profile and a legacy spectrum row); Carol owns A2. Person 6 holds an
// operator permit for an instrument.
function an_seed()
{
  an_boot();
  $f   = an_connect( 'fixture' );
  $ids = an_ids();
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'analytePerson', 'analyte', 'bufferLink', 'bufferPerson', 'buffer', 'solutionAnalyte', 'solutionBuffer',
                   'solutionPerson', 'solution', 'operationRecord', 'extinctionProfile', 'spectrum', 'permits',
                   'instrument', 'lab', 'an_obs', 'an_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  $f->query( "INSERT INTO lab ( labID, labGUID, name ) VALUES ( 1, UUID(), 'an-lab' )" );
  $f->query( "INSERT INTO instrument ( instrumentID, labID, name, radialCalID, opsys1, opsys2, opsys3 )
              VALUES ( 1, 1, 'an-instrument', 0, 'UV/visible', '(not installed)', '(not installed)' )" );
  $f->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 6, 1 )' );

  $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, type, sequence, vbar, description, spectrum, molecularWeight, gradientForming )
              VALUES ( 1, '{$ids['A1']}', 'Protein', 'ACDEFGHIK', 0.73, 'A1', '280/1.5', 12345.5, 0 )" );
  $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, type, description ) VALUES ( 2, '{$ids['A2']}', 'Other', 'A2' )" );
  $f->query( "INSERT INTO analyte ( analyteID, analyteGUID, type, sequence, vbar, description, spectrum, molecularWeight, gradientForming,
                                    doubleStranded, complement, _3prime, _5prime, sodium, potassium, lithium, magnesium, calcium )
              VALUES ( 3, '{$ids['A3']}', 'DNA', 'ACGTACGT', 0.55, 'A3', '260/2.5', 5000, 0, 1, 0, 1, 0, 0.5, 0.25, 0.125, 0.0625, 0.03125 )" );
  $f->query( 'INSERT INTO analytePerson ( analyteID, personID ) VALUES ( 1, 2 ), ( 2, 3 ), ( 3, 2 )' );
  $f->query( "INSERT INTO extinctionProfile ( componentID, componentType, valueType, xml ) VALUES
              ( 3, 'Analyte', 'molarExtinction', '<profile>kept</profile>' ),
              ( 2, 'Analyte', 'molarExtinction', '<profile>of A2</profile>' ),
              ( 1, 'Buffer', 'molarExtinction', '<profile>buffer one</profile>' )" );
  $f->query( "INSERT INTO spectrum ( componentID, componentType, opticsType, lambda, molarCoefficient ) VALUES ( 3, 'Analyte', 'Extinction', 260, 2.5 )" );

  $f->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 1, '{$ids['B1']}', 'B1' )" );
  $f->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 1, 2, 0 )' );
  $f->query( "INSERT INTO solution ( solutionID, solutionGUID, description, commonVbar20, storageTemp, notes ) VALUES ( 1, '{$ids['S1']}', 'S-1', 0.73, 4, 'seed' )" );
  $f->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 1, 2 )' );
  $f->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 1, 1 )' );
  $f->query( 'INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 1, 1, 0.5 )' );
  $f->close();
}

function an_json( $payload )
{
  return json_encode( $payload, JSON_UNESCAPED_SLASHES );
}

// CALL a procedure as a person, returning every result set
function an_call( $db, $proc, $who, $args = array() )
{
  $p   = an_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function an_save_sql( $db, $who, $key, $revision, $body, $entry = 'save_analyte' )
{
  $p = an_people()[ $who ];
  return "CALL $entry(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                   array( $p[0], $p[1], 1, $key, $revision, is_array( $body ) ? an_json( $body ) : $body ) ) ) . ')';
}

// save_analyte (or the import entry) and return its one result row
function an_save( $db, $who, $key, $revision, $payload, $version = 1, $entry = 'save_analyte' )
{
  $sets = an_call( $db, $entry, $who, array( $version, $key, $revision, is_array( $payload ) ? an_json( $payload ) : $payload ) );
  assert_eq( 1, count( $sets ), "$entry returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$entry returns one row" );
  return $sets[0][0];
}

// A payload array. $fields is a PHP array; an empty one encodes as an object. $ext is null or a list of pairs.
function an_body( $intent, $guid, $owner, $fields, $ext = null )
{
  return array( 'intent' => $intent, 'analyte_guid' => $guid, 'owner_id' => $owner,
                'fields' => (object) $fields, 'extinction' => $ext );
}

function an_fields( $over = array() )
{
  return array_merge( array( 'type' => 'Protein', 'sequence' => 'ACDEFGHIKL', 'vbar' => '0.7273', 'description' => 'Ana new',
                             'molecular_weight' => '12345.5', 'gradient_forming' => 0 ), $over );
}

function an_pair( $wl, $val )
{
  return array( 'wavelength' => $wl, 'value' => $val );
}

function an_create_body( $guid = null, $over = array() )
{
  $body = an_body( 'create', $guid ?: uuid(), 2, an_fields() );
  foreach ( $over as $k => $v )
    $body[ $k ] = $v;
  return $body;
}

function an_edit_body( $guid, $fields, $ext = null )
{
  return an_body( 'edit', $guid, 2, $fields, $ext );
}

// The durable state the independent reader sees: every table the save touches or must preserve.
function an_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: an_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'analyte'           => 'SELECT *, vbar + 0e0 AS vbar_e, molecularWeight + 0e0 AS mw_e FROM analyte ORDER BY analyteID',
    'analytePerson'     => 'SELECT * FROM analytePerson ORDER BY analyteID',
    'extinctionProfile' => 'SELECT * FROM extinctionProfile ORDER BY profileID',
    'spectrum'          => 'SELECT * FROM spectrum ORDER BY spectrumID',
    'buffer'            => 'SELECT * FROM buffer ORDER BY bufferID',
    'solution'          => 'SELECT * FROM solution ORDER BY solutionID',
    'solutionAnalyte'   => 'SELECT * FROM solutionAnalyte ORDER BY solutionID, analyteID',
    'operationRecord'   => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

// One analyte as the reader sees it
function an_analyte( $guid )
{
  $reader = an_connect( 'reader' );
  $row    = q( $reader, "SELECT *, vbar + 0e0 AS vbar_e, molecularWeight + 0e0 AS mw_e FROM analyte WHERE analyteGUID = '$guid'" );
  $id     = $row ? (int) $row[0]['analyteID'] : 0;
  $out    = array( 'analyte' => $row ? $row[0] : null,
                   'person'  => q( $reader, "SELECT personID FROM analytePerson WHERE analyteID = $id" ),
                   'profile' => q( $reader, "SELECT profileID, valueType, xml FROM extinctionProfile WHERE componentID = $id AND componentType = 'Analyte' ORDER BY profileID" ) );
  $reader->close();
  return $out;
}

function an_count( $sql )
{
  $reader = an_connect( 'reader' );
  $n      = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

function an_rev( $id )
{
  return (int) an_count( "SELECT rowVersion FROM analyte WHERE analyteID = $id" );
}

// The stored single-precision value of a decimal text, as a double
function an_f32( $text )
{
  return unpack( 'f', pack( 'f', (float) $text ) )[1];
}

function assert_f32_an( $text, $actual, $msg = '' )
{
  $e = an_f32( $text );
  if ( abs( $e - (float) $actual ) > 1e-9 * max( 1.0, abs( $e ) ) )
    throw new TestFailure( ( $msg ? "$msg: " : '' ) . "expected the FLOAT of $text ($e), got $actual" );
}

function an_obs( $where = '1' )
{
  $reader = an_connect( 'reader' );
  $rows   = q( $reader, "SELECT * FROM an_obs WHERE $where ORDER BY seq" );
  $reader->close();
  return $rows;
}

function an_clear_obs()
{
  $f = an_connect( 'fixture' );
  $f->query( 'DELETE FROM an_obs' );
  $f->close();
}

function an_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = an_connect( 'fixture' );
  $f->query( "INSERT INTO an_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function an_disarm()
{
  $f = an_connect( 'fixture' );
  $f->query( 'DELETE FROM an_fail' );
  $f->close();
}

function an_async( $db, $sql )
{
  $db->query( $sql, MYSQLI_ASYNC );
}

function an_reap( $db )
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

function an_error_code( callable $fn )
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
// Characterization of the current write path: new_analyte, update_analyte, set_nucleotide_info and
// the extinction profile procedures, called as the desktop does
// ---------------------------------------------------------------------------------------------

function an_legacy( $db, $proc, $args )
{
  $sets = an_call( $db, $proc, 'alice', $args );
  return (int) $sets[0][0]['status'];
}

function test_an_t1_legacy_create_and_edit_are_the_oracle()
{
  an_seed();
  $legacy = an_connect( 'legacy' );
  $guid   = uuid();
  // The desktop sends QString::number values: new_analyte, then set_nucleotide_info for DNA, then the profile
  assert_eq( 0, an_legacy( $legacy, 'new_analyte', array( $guid, 'DNA', 'ACGTACGT', '0.55', 'Legacy', '260/2.5', '5000', 0, 2 ) ), 'new_analyte' );
  $id = (int) q1( $legacy, 'SELECT @LAST_INSERT_ID' );
  assert_eq( 0, an_legacy( $legacy, 'set_nucleotide_info', array( $id, 1, 0, 1, 0, '0.5', '0.25', '0.125', '0.0625', '0.03125' ) ), 'set_nucleotide_info' );
  $created = an_analyte( $guid );
  assert_eq( array( array( 'personID' => 2 ) ), $created['person'], 'new_analyte writes the owner link' );

  // The same inputs through save_analyte store the same values
  $db  = an_connect();
  $new = uuid();
  $row = an_save( $db, 'alice', uuid(), null, an_body( 'create', $new, 2,
           array( 'type' => 'DNA', 'sequence' => 'ACGTACGT', 'vbar' => '0.55', 'description' => 'Legacy', 'spectrum' => '260/2.5',
                  'molecular_weight' => '5000', 'gradient_forming' => 0, 'double_stranded' => 1, 'complement' => 0,
                  'three_prime' => 1, 'five_prime' => 0, 'sodium' => '0.5', 'potassium' => '0.25', 'lithium' => '0.125',
                  'magnesium' => '0.0625', 'calcium' => '0.03125' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'save outcome' );
  $mine = an_analyte( $new );
  foreach ( array( 'type', 'sequence', 'vbar_e', 'description', 'spectrum', 'mw_e', 'gradientForming', 'doubleStranded', 'complement',
                   '_3prime', '_5prime', 'sodium', 'potassium', 'lithium', 'magnesium', 'calcium' ) as $c )
    assert_eq( $created['analyte'][ $c ], $mine['analyte'][ $c ], "stored $c equals the legacy path" );
  assert_eq( $created['person'], $mine['person'], 'owner link equals the legacy path' );

  // The desktop edit: update_analyte rewrites the seven columns and leaves the nucleotide columns alone
  $before = an_analyte( $guid );
  assert_eq( 0, an_legacy( $legacy, 'update_analyte', array( $id, 'DNA', 'ACGTAC', '0.56', 'Legacy 2', '260/3', '4000', 1 ) ), 'update_analyte' );
  $edited = an_analyte( $guid );
  assert_eq( 'Legacy 2', $edited['analyte']['description'], 'description rewritten' );
  assert_eq( $before['analyte']['sodium'], $edited['analyte']['sodium'], 'nucleotide columns kept by update_analyte' );
  assert_eq( array( array( 'personID' => 2 ) ), $edited['person'], 'owner kept' );
}

// ---------------------------------------------------------------------------------------------
// Create, edit, clear, replace the extinction profile
// ---------------------------------------------------------------------------------------------

function test_an_create_a_protein()
{
  an_seed();
  $db     = an_connect();
  $before = an_state();
  $guid   = uuid();
  $key    = uuid();
  $row    = an_save( $db, 'alice', $key, null, an_create_body( $guid ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( $guid, $row['analyte_guid'], 'identity' );

  $a = an_analyte( $guid );
  assert_eq( (int) $row['analyte_id'], (int) $a['analyte']['analyteID'], 'returned ID' );
  assert_eq( 'Protein', $a['analyte']['type'], 'type' );
  assert_eq( 'ACDEFGHIKL', $a['analyte']['sequence'], 'sequence' );
  assert_f32_an( '0.7273', $a['analyte']['vbar_e'], 'vbar' );
  assert_eq( 'Ana new', $a['analyte']['description'], 'description' );
  assert_eq( null, $a['analyte']['spectrum'], 'spectrum not carried' );
  assert_f32_an( '12345.5', $a['analyte']['mw_e'], 'molecular weight' );
  assert_eq( 0, (int) $a['analyte']['gradientForming'], 'gradient forming' );
  foreach ( array( 'doubleStranded', 'complement', '_3prime', '_5prime', 'sodium', 'potassium', 'lithium', 'magnesium', 'calcium' ) as $c )
    assert_eq( 0, (float) $a['analyte'][ $c ], "$c takes the table default" );
  assert_eq( array( array( 'personID' => 2 ) ), $a['person'], 'owner link' );
  assert_eq( array(), $a['profile'], 'no extinction profile was asked for' );
  assert_eq( (int) $a['analyte']['rowVersion'], (int) $row['revision'], 'returned revision is the root revision' );
  $rec = q( an_connect( 'reader' ), 'SELECT * FROM operationRecord' );
  assert_eq( 1, count( $rec ), 'one operation record' );
  assert_eq( 'analyte.save', $rec[0]['kind'], 'record kind' );
  assert_eq( 2, (int) $rec[0]['actingPersonID'], 'record actor' );

  $after = an_state();
  foreach ( array( 'extinctionProfile', 'spectrum', 'buffer', 'solution', 'solutionAnalyte' ) as $t )
    assert_eq( $before[ $t ], $after[ $t ], "$t unchanged" );
  assert_eq( $before['analyte'], array_slice( $after['analyte'], 0, 3 ), 'seed analytes unchanged' );
  assert_eq( 4, count( $after['analyte'] ), 'one new analyte only' );
}

function test_an_create_a_nucleotide_with_an_extinction_profile()
{
  an_seed();
  $db   = an_connect();
  $guid = uuid();
  $ext  = array( an_pair( '280', '1.25e4' ), an_pair( '260', '2.5' ), an_pair( '230.5', '0.125' ) );
  $row  = an_save( $db, 'alice', uuid(), null, an_body( 'create', $guid, 2,
            an_fields( array( 'type' => 'RNA', 'spectrum' => '230.5/0.125', 'double_stranded' => 0, 'complement' => 1,
                              'three_prime' => 0, 'five_prime' => 1, 'sodium' => '1', 'potassium' => '0', 'lithium' => '0',
                              'magnesium' => '0.5', 'calcium' => '0.25' ) ), $ext ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $a = an_analyte( $guid );
  assert_eq( 'RNA', $a['analyte']['type'], 'type' );
  assert_eq( 1, (int) $a['analyte']['complement'], 'complement' );
  assert_eq( 1, (int) $a['analyte']['_5prime'], '5 prime' );
  assert_eq( 0.5, (float) $a['analyte']['magnesium'], 'magnesium' );
  assert_eq( 1, count( $a['profile'] ), 'one profile row' );
  assert_eq( 'molarExtinction', $a['profile'][0]['valueType'], 'value type as the desktop writes it' );
  $id  = (int) $a['analyte']['analyteID'];
  $xml = $a['profile'][0]['xml'];
  assert_true( strpos( $xml, "componentID=\"$id\" componentType=\"Analyte\" valueType=\"molarExtinction\"" ) !== false, 'the profile names its analyte' );
  // The exact text the desktop's profile writer produces for the same pairs
  $expected = "<?xml version=\"1.0\"?>\n<!DOCTYPE US_EProfile>\n<EProfileData version=\"1.0\">\n"
            . "    <extinctionProfile componentID=\"$id\" componentType=\"Analyte\" valueType=\"molarExtinction\">\n"
            . "        <extinction wavelength=\"230.5\" value=\"0.125\"/>\n        <extinction wavelength=\"260\" value=\"2.5\"/>\n"
            . "        <extinction wavelength=\"280\" value=\"1.25e4\"/>\n    </extinctionProfile>\n</EProfileData>\n";
  assert_eq( $expected, $xml, 'the profile text is the desktop writer\'s format' );
  preg_match_all( '/<extinction wavelength="([^"]+)" value="([^"]+)"\/>/', $xml, $m, PREG_SET_ORDER );
  assert_eq( array( array( '230.5', '0.125' ), array( '260', '2.5' ), array( '280', '1.25e4' ) ),
             array_map( function ( $x ) { return array( $x[1], $x[2] ); }, $m ), 'pairs are in wavelength order' );
}

function test_an_edit_changes_fields_and_leaves_the_rest_alone()
{
  an_seed();
  $db   = an_connect();
  $ids  = an_ids();
  $rev  = an_rev( 3 );
  $cat  = an_state();
  an_clear_obs();
  $row = an_save( $db, 'alice', uuid(), $rev, an_edit_body( $ids['A3'], array( 'vbar' => '0.5612', 'sodium' => '0.75' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'edit outcome' );
  assert_eq( 3, (int) $row['analyte_id'], 'same identity' );
  $a = an_analyte( $ids['A3'] )['analyte'];
  assert_f32_an( '0.5612', $a['vbar_e'], 'vbar changed' );
  assert_eq( 0.75, (float) $a['sodium'], 'sodium changed' );
  foreach ( array( 'type' => 'DNA', 'sequence' => 'ACGTACGT', 'description' => 'A3', 'spectrum' => '260/2.5' ) as $c => $v )
    assert_eq( $v, $a[ $c ], "omitted $c kept" );
  assert_eq( array( 1, 0, 1, 0 ), array( (int) $a['doubleStranded'], (int) $a['complement'], (int) $a['_3prime'], (int) $a['_5prime'] ), 'omitted flags kept' );
  assert_eq( array( 0.25, 0.125, 0.0625, 0.03125 ), array( (float) $a['potassium'], (float) $a['lithium'], (float) $a['magnesium'], (float) $a['calcium'] ), 'omitted ions kept' );
  assert_f32_an( '5000', $a['mw_e'], 'omitted molecular weight kept' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );
  assert_eq( (int) $row['revision'], an_rev( 3 ), 'returned revision is stored' );
  $after = an_state();
  foreach ( array( 'extinctionProfile', 'spectrum', 'buffer', 'solution', 'solutionAnalyte', 'analytePerson' ) as $t )
    assert_eq( $cat[ $t ], $after[ $t ], "$t untouched" );
  assert_eq( array( $cat['analyte'][0], $cat['analyte'][1] ), array( $after['analyte'][0], $after['analyte'][1] ), 'other analytes untouched' );
  assert_eq( 1, count( an_obs( "tbl = 'analyte'" ) ), 'root written once by the edit' );
  $log = array_map( function ( $r ) { return $r['tbl'] . $r['op']; }, an_obs() );
  assert_eq( array( 'analyteU', 'operationRecordU' ), array_slice( $log, -2 ), 'the root is the last aggregate write' );
}

function test_an_clear_every_nullable_column()
{
  an_seed();
  $db  = an_connect();
  $row = an_save( $db, 'alice', uuid(), an_rev( 3 ), an_edit_body( an_ids()['A3'],
           array( 'sequence' => null, 'vbar' => null, 'description' => null, 'spectrum' => null, 'molecular_weight' => null,
                  'sodium' => null, 'potassium' => null, 'lithium' => null, 'magnesium' => null, 'calcium' => null ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $a = an_analyte( an_ids()['A3'] )['analyte'];
  foreach ( array( 'sequence', 'vbar', 'description', 'spectrum', 'molecularWeight', 'sodium', 'potassium', 'lithium', 'magnesium', 'calcium' ) as $c )
    assert_eq( null, $a[ $c ], "$c cleared" );
  assert_eq( 'DNA', $a['type'], 'type kept' );
  assert_eq( 1, an_count( 'SELECT COUNT(*) FROM analytePerson WHERE analyteID = 3' ), 'owner link remains' );
}

function test_an_replace_the_extinction_profile_in_place()
{
  an_seed();
  $db     = an_connect();
  $reader = an_connect( 'reader' );
  $g      = an_ids()['A3'];
  $other  = q( $reader, "SELECT * FROM extinctionProfile WHERE componentID <> 3 OR componentType <> 'Analyte' ORDER BY profileID" );
  $pid    = (int) q1( $reader, "SELECT profileID FROM extinctionProfile WHERE componentID = 3 AND componentType = 'Analyte'" );
  $spec   = q( $reader, 'SELECT * FROM spectrum ORDER BY spectrumID' );
  an_clear_obs();
  $row = an_save( $db, 'alice', uuid(), an_rev( 3 ), an_edit_body( $g, array(), array( an_pair( '260', '3' ), an_pair( '280', '4' ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $a = an_analyte( $g );
  assert_eq( 1, count( $a['profile'] ), 'still one profile row' );
  assert_eq( $pid, (int) $a['profile'][0]['profileID'], 'the stored row is updated, not replaced' );
  assert_true( strpos( $a['profile'][0]['xml'], 'wavelength="260" value="3"' ) !== false && strpos( $a['profile'][0]['xml'], 'kept' ) === false, 'the new pairs replace the old text' );
  $reader->query( 'COMMIT' );
  assert_eq( $other, q( $reader, "SELECT * FROM extinctionProfile WHERE componentID <> 3 OR componentType <> 'Analyte' ORDER BY profileID" ), 'other profiles untouched' );
  assert_eq( $spec, q( $reader, 'SELECT * FROM spectrum ORDER BY spectrumID' ), 'legacy spectrum rows untouched' );
  assert_eq( 1, count( an_obs( "tbl = 'extinctionProfile'" ) ), 'one profile write' );
  // The same pairs again rewrite nothing
  an_clear_obs();
  $row2 = an_save( $db, 'alice', uuid(), $row['revision'], an_edit_body( $g, array(), array( an_pair( '280', '4' ), an_pair( '260', '3' ) ) ) );
  assert_eq( 'SAVED', $row2['outcome'], 'same pairs' );
  assert_eq( 0, count( an_obs( "tbl = 'extinctionProfile'" ) ), 'an identical profile is not rewritten' );
  assert_true( (int) $row2['revision'] > (int) $row['revision'], 'the revision still advances' );
  // Creating a profile where there was none
  $row3 = an_save( $db, 'alice', uuid(), an_rev( 1 ), an_edit_body( an_ids()['A1'], array(), array( an_pair( '280', '1.5' ) ) ) );
  assert_eq( 'SAVED', $row3['outcome'], 'profile for an analyte that had none' );
  assert_eq( 1, count( an_analyte( an_ids()['A1'] )['profile'] ), 'one profile row' );
}

function test_an_a_profile_survives_an_unrelated_edit()
{
  an_seed();
  $db     = an_connect();
  $reader = an_connect( 'reader' );
  $prof   = q( $reader, 'SELECT * FROM extinctionProfile ORDER BY profileID' );
  $spec   = q( $reader, 'SELECT * FROM spectrum ORDER BY spectrumID' );
  an_clear_obs();
  $row = an_save( $db, 'alice', uuid(), an_rev( 3 ), an_edit_body( an_ids()['A3'], array( 'description' => 'renamed' ), null ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $reader->query( 'COMMIT' );
  assert_eq( $prof, q( $reader, 'SELECT * FROM extinctionProfile ORDER BY profileID' ), 'extinction profiles byte for byte' );
  assert_eq( $spec, q( $reader, 'SELECT * FROM spectrum ORDER BY spectrumID' ), 'spectrum byte for byte' );
  assert_eq( 0, count( an_obs( "tbl = 'extinctionProfile'" ) ), 'no write to the profile in the log' );
}

function test_an_an_edit_that_repeats_stored_values_advances_the_revision()
{
  an_seed();
  $db  = an_connect();
  $rev = an_rev( 1 );
  $row = an_save( $db, 'alice', uuid(), $rev, an_edit_body( an_ids()['A1'], array( 'description' => 'A1' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );
  assert_eq( 'INVALID_PAYLOAD', an_save( $db, 'alice', uuid(), $row['revision'], an_edit_body( an_ids()['A1'], array() ) )['outcome'], 'an edit that carries nothing' );
}

// ---------------------------------------------------------------------------------------------
// Failure at every write boundary leaves the previous aggregate
// ---------------------------------------------------------------------------------------------

function test_an_failure_after_the_root_and_after_each_child_write()
{
  $ids    = an_ids();
  $create = array( array( 'operationRecord', 1 ), array( 'analyte', 1 ), array( 'analytePerson', 1 ), array( 'extinctionProfile', 1 ),
                   array( 'analyte', 2 ), array( 'operationRecord', 2 ) );
  $edit   = array( array( 'operationRecord', 1 ), array( 'extinctionProfile', 1 ), array( 'analyte', 1 ), array( 'operationRecord', 2 ) );
  foreach ( array( 'create' => $create, 'edit' => $edit ) as $mode => $points )
    foreach ( $points as $pt )
    {
      list( $tbl, $n ) = $pt;
      an_seed();
      $db   = an_connect();
      $rev  = an_rev( 3 );
      $body = $mode === 'create' ? an_create_body( uuid(), array( 'extinction' => array( an_pair( '280', '1' ) ) ) )
            : an_edit_body( $ids['A3'], array( 'description' => 'replaced' ), array( an_pair( '280', '9' ) ) );
      $before = an_state();
      an_arm( $tbl, $n );
      $row = an_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$mode failing write $n on $tbl: outcome" );
      assert_eq( null, $row['analyte_id'], "$mode $tbl#$n no identity" );
      assert_eq( $before, an_state(), "$mode $tbl#$n: the complete previous aggregate, no revision, no operation record" );
      assert_true( count( an_obs( "tbl = '$tbl'" ) ) >= $n, "$mode $tbl#$n: the observation log shows the writes that happened" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$mode $tbl#$n: no transaction left open" );
      an_disarm();
      assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body )['outcome'], "$mode $tbl#$n: a clean retry saves" );
    }
}

function test_an_an_observer_sees_only_complete_states_during_the_save()
{
  an_seed();
  $db     = an_connect();
  $obs    = an_connect( 'reader' );
  $guid   = uuid();
  $before = an_state();
  an_arm( 'extinctionProfile', 1, 'sleep', 3 );
  an_async( $db, an_save_sql( $db, 'alice', uuid(), null, an_create_body( $guid, array( 'extinction' => array( an_pair( '280', '1' ) ) ) ) ) );
  // The observation tables are locked while the hook sleeps, so the wait watches the server's thread list
  $root     = an_connect( 'root' );
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep' AND db = '" . an_name() . "'" );
    usleep( 100000 );
  }
  assert_true( $asleep >= 1, 'the save reached its profile write' );
  assert_eq( $before, an_state( $obs ), 'during the open transaction the observer sees the previous state only' );
  assert_eq( 'SAVED', an_reap( $db )[0]['outcome'], 'save finishes' );
  an_disarm();
  assert_eq( 1, count( an_analyte( $guid )['profile'] ), 'the committed state is complete' );
}

// ---------------------------------------------------------------------------------------------
// Retry, conflict, races
// ---------------------------------------------------------------------------------------------

function test_an_retry_with_the_same_key_commits_once()
{
  an_seed();
  $db   = an_connect();
  $key  = uuid();
  $body = an_create_body( uuid(), array( 'extinction' => array( an_pair( '280', '1' ) ) ) );
  $one  = an_save( $db, 'alice', $key, null, $body );
  assert_eq( 'SAVED', $one['outcome'] );
  $state = an_state();
  $two   = an_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $two['outcome'], 'retry outcome' );
  assert_eq( array( $one['analyte_id'], $one['analyte_guid'], $one['revision'] ), array( $two['analyte_id'], $two['analyte_guid'], $two['revision'] ), 'original result' );
  assert_eq( $state, an_state(), 'no new rows' );
  // After an edit moved the revision on, the retry still returns the original receipt
  an_save( $db, 'alice', uuid(), $one['revision'], an_edit_body( $body['analyte_guid'], array( 'description' => 'later' ) ) );
  $three = an_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $three['outcome'], 'late retry' );
  assert_eq( (int) $one['revision'], (int) $three['revision'], 'the original revision' );
  // The extinction pairs may be listed in any order
  $key2 = uuid();
  $b2   = an_create_body( uuid(), array( 'extinction' => array( an_pair( '260', '2' ), an_pair( '280', '1' ) ) ) );
  assert_eq( 'SAVED', an_save( $db, 'alice', $key2, null, $b2 )['outcome'] );
  $b2['extinction'] = array( an_pair( '280', '1' ), an_pair( '260', '2' ) );
  assert_eq( 'REPLAYED', an_save( $db, 'alice', $key2, null, $b2 )['outcome'], 'the order of pairs does not matter' );
  // Present authority is checked first: another person with the same key gets a conflict, and a revoked owner is refused
  assert_eq( 'KEY_CONFLICT', an_save( $db, 'carol', $key, null, $body )['outcome'], 'another person cannot replay the key' );
  $root = an_connect( 'root' );
  $root->query( "UPDATE analytePerson SET personID = 3 WHERE analyteID = {$one['analyte_id']}" );
  assert_eq( 'NOT_PERMITTED', an_save( $db, 'alice', $key, null, $body )['outcome'], 'a retry after the authority is gone is refused' );
  $root->query( "DELETE FROM analyte WHERE analyteID = {$one['analyte_id']}" );
  assert_eq( 'NOT_FOUND', an_save( $db, 'alice', $key, null, $body )['outcome'], 'a retry after the analyte is deleted reports it missing' );
}

function test_an_same_key_with_changed_contents_conflicts()
{
  an_seed();
  $db   = an_connect();
  $key  = uuid();
  $body = an_create_body( uuid(), array( 'extinction' => array( an_pair( '280', '1' ) ) ) );
  $one  = an_save( $db, 'alice', $key, null, $body );
  $cases = array(
    'changed field'      => array_merge( $body, array( 'fields' => (object) an_fields( array( 'description' => 'other' ) ) ) ),
    'changed type'       => array_merge( $body, array( 'fields' => (object) an_fields( array( 'type' => 'Other' ) ) ) ),
    'changed vbar'       => array_merge( $body, array( 'fields' => (object) an_fields( array( 'vbar' => '0.7274' ) ) ) ),
    'extra optional'     => array_merge( $body, array( 'fields' => (object) an_fields( array( 'sodium' => '1' ) ) ) ),
    'null for omitted'   => array_merge( $body, array( 'fields' => (object) an_fields( array( 'spectrum' => null ) ) ) ),
    'changed target'     => array_merge( $body, array( 'analyte_guid' => uuid() ) ),
    'changed value'      => array_merge( $body, array( 'extinction' => array( an_pair( '280', '2' ) ) ) ),
    'changed wavelength' => array_merge( $body, array( 'extinction' => array( an_pair( '281', '1' ) ) ) ),
    'no extinction'      => array_merge( $body, array( 'extinction' => null ) ),
  );
  $mid = an_state();
  foreach ( $cases as $label => $c )
    assert_eq( 'KEY_CONFLICT', an_save( $db, 'alice', $key, null, $c )['outcome'], $label );
  $ekey  = uuid();
  $ebody = an_edit_body( $body['analyte_guid'], array( 'description' => 'e' ) );
  $e     = an_save( $db, 'alice', $ekey, $one['revision'], $ebody );
  assert_eq( 'SAVED', $e['outcome'] );
  $after = an_state();
  assert_eq( 'KEY_CONFLICT', an_save( $db, 'alice', $ekey, $e['revision'], $ebody )['outcome'], 'changed expected revision' );
  assert_eq( $after, an_state(), 'state unchanged by the conflicts' );
  assert_true( $mid !== $after, 'the edit changed state' );
}

// The MyISAM observation tables take table locks for a whole statement, so a statement that waits on a
// row lock while it fires a trigger would hold them against the other session. The claim INSERT is such a
// statement, so the races run without the operationRecord insert trigger.
function an_without_claim_trigger( callable $fn )
{
  $root = an_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS an_ai_operationRecord' );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER an_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL an_hook( 'operationRecord', 'I' )" );
  }
}

function test_an_concurrent_identical_requests_commit_once()
{
  an_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      an_seed();
      $a    = an_connect();
      $b    = an_connect();
      $key  = uuid();
      $sql  = an_save_sql( $a, 'alice', $key, null, an_create_body( uuid(), array( 'extinction' => array( an_pair( '280', '1' ) ) ) ) );
      an_async( $a, $sql );
      an_async( $b, $sql );
      $ra = an_reap( $a )[0];
      $rb = an_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( array( $ra['analyte_id'], $ra['analyte_guid'], $ra['revision'] ), array( $rb['analyte_id'], $rb['analyte_guid'], $rb['revision'] ), "round $round same identity and revision" );
      assert_eq( 4, an_count( 'SELECT COUNT(*) FROM analyte' ), "round $round one new analyte" );
      assert_eq( 1, an_count( 'SELECT COUNT(*) FROM operationRecord' ), "round $round one record" );
    }
  } );
}

function test_an_racing_edits_from_one_revision_commit_one()
{
  an_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      an_seed();
      $g   = uuid();
      $new = an_save( an_connect(), 'alice', uuid(), null, an_create_body( $g ) );
      $a   = an_connect();
      $b   = an_connect();
      $ea  = an_edit_body( $g, array( 'description' => 'from A' ), array( an_pair( '280', '7' ) ) );
      $eb  = an_edit_body( $g, array( 'vbar' => '0.65' ) );
      an_async( $a, an_save_sql( $a, 'alice', uuid(), $new['revision'], $ea ) );
      an_async( $b, an_save_sql( $b, 'alice', uuid(), $new['revision'], $eb ) );
      $ra = an_reap( $a )[0];
      $rb = an_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
      $s = an_analyte( $g );
      if ( $ra['outcome'] === 'SAVED' )
      {
        assert_eq( 'from A', $s['analyte']['description'], 'winner A description' );
        assert_f32_an( '0.7273', $s['analyte']['vbar_e'], 'loser B vbar not applied' );
        assert_eq( 1, count( $s['profile'] ), 'winner A profile' );
      }
      else
      {
        assert_eq( 'Ana new', $s['analyte']['description'], 'loser A description not applied' );
        assert_f32_an( '0.65', $s['analyte']['vbar_e'], 'winner B vbar' );
        assert_eq( 0, count( $s['profile'] ), 'loser A profile not applied' );
      }
      $win = $ra['outcome'] === 'SAVED' ? $ra : $rb;
      assert_eq( (int) $win['revision'], (int) $s['analyte']['rowVersion'], 'winner revision is stored' );
    }
  } );
}

// A copy of the SQL with the analyte lock removed must lose an update: the racing test above can fail.
function test_an_negative_control_without_the_analyte_lock_both_racing_edits_commit()
{
  $src = cfg( 'sqldir' );
  $tmp = sys_get_temp_dir() . '/us3_an_nolock_' . getmypid();
  mkdir( $tmp );
  foreach ( glob( "$src/*.sql" ) as $f )
    copy( $f, "$tmp/" . basename( $f ) );
  $sql = file_get_contents( "$tmp/us3_analyte_save_procs.sql" );
  $needle = "FROM   analyte WHERE analyteID = l_analyte_id AND analyteGUID = l_analyte_guid FOR UPDATE;";
  assert_true( strpos( $sql, $needle ) !== false, 'the lock statement is where the control expects it' );
  file_put_contents( "$tmp/us3_analyte_save_procs.sql", str_replace( $needle, "FROM   analyte WHERE analyteID = l_analyte_id AND analyteGUID = l_analyte_guid;", $sql ) );

  $name = cfg( 'db' ) . '_annl';
  load_instance( $name, null, $tmp );
  $root = connect( 'root' );
  $root->select_db( $name );
  an_insert_people( $root );
  $ids = an_ids();
  $root->query( "INSERT INTO analyte ( analyteID, analyteGUID, type, description, vbar ) VALUES ( 1, '{$ids['A1']}', 'Protein', 'A1', 0.7 )" );
  $root->query( 'INSERT INTO analytePerson ( analyteID, personID ) VALUES ( 1, 2 )' );
  $both = 0;
  for ( $round = 0; $round < 10 && $both === 0; $round++ )
  {
    $rev = (int) q1( $root, 'SELECT rowVersion FROM analyte WHERE analyteID = 1' );
    $a   = an_connect( 'root', $name );
    $b   = an_connect( 'root', $name );
    an_async( $a, an_save_sql( $a, 'alice', uuid(), $rev, an_edit_body( $ids['A1'], array( 'description' => "A$round" ) ) ) );
    an_async( $b, an_save_sql( $b, 'alice', uuid(), $rev, an_edit_body( $ids['A1'], array( 'vbar' => '0.65' ) ) ) );
    $o = array( an_reap( $a )[0]['outcome'], an_reap( $b )[0]['outcome'] );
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

function test_an_authority_is_enforced_and_refusals_change_nothing()
{
  an_seed();
  $db  = an_connect();
  $ids = an_ids();
  $cases = array(
    'carol edits alice\'s analyte'       => array( 'carol', an_rev( 1 ), an_body( 'edit', $ids['A1'], 2, array( 'description' => 'hijack' ) ), 'NOT_PERMITTED' ),
    'carol replaces alice\'s profile'    => array( 'carol', an_rev( 3 ), an_body( 'edit', $ids['A3'], 2, array(), array( an_pair( '1', '1' ) ) ), 'NOT_PERMITTED' ),
    'alice edits carol\'s analyte'       => array( 'alice', an_rev( 2 ), an_body( 'edit', $ids['A2'], 3, array( 'description' => 'x' ) ), 'NOT_PERMITTED' ),
    'level 0 person creates'             => array( 'zero', null, an_body( 'create', uuid(), 5, an_fields() ), 'NOT_PERMITTED' ),
    'level 0 person edits her own none'  => array( 'zero', an_rev( 1 ), an_body( 'edit', $ids['A1'], 5, array( 'description' => 'x' ) ), 'NOT_PERMITTED' ),
    'an operator edits alice\'s analyte' => array( 'oper', an_rev( 1 ), an_body( 'edit', $ids['A1'], 2, array( 'description' => 'x' ) ), 'NOT_PERMITTED' ),
    'owner not the stored owner'         => array( 'alice', an_rev( 1 ), an_body( 'edit', $ids['A1'], 3, array( 'description' => 'x' ) ), 'INVALID_PAYLOAD' ),
    'owner does not exist'               => array( 'admin', null, an_body( 'create', uuid(), 99, an_fields() ), 'NOT_PERMITTED' ),
  );
  foreach ( $cases as $label => $c )
  {
    $before = an_state();
    assert_eq( $c[3], an_save( $db, $c[0], uuid(), $c[1], $c[2] )['outcome'], $label );
    assert_eq( $before, an_state(), "$label: durable state unchanged" );
  }
  // Missing is distinct from refused, as verify_analyte_permission reports them
  assert_eq( 'NOT_FOUND', an_save( $db, 'carol', uuid(), an_rev( 1 ), an_edit_body( uuid(), array( 'description' => 'x' ) ) )['outcome'], 'a missing analyte is NOT_FOUND for another person' );
  // The owner, an administrator, and an operator creating for an investigator may save
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ) )['outcome'], 'owner creates' );
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), an_rev( 1 ), an_edit_body( $ids['A1'], array( 'description' => 'by owner' ) ) )['outcome'], 'owner edits' );
  assert_eq( 'SAVED', an_save( $db, 'admin', uuid(), an_rev( 2 ), an_body( 'edit', $ids['A2'], 3, array( 'description' => 'by admin' ), array( an_pair( '280', '5' ) ) ) )['outcome'], 'admin edits carol\'s analyte' );
  assert_eq( 'SAVED', an_save( $db, 'admin', uuid(), null, an_body( 'create', uuid(), 3, an_fields() ) )['outcome'], 'admin creates for carol' );
  assert_eq( 'SAVED', an_save( $db, 'oper', uuid(), null, an_body( 'create', uuid(), 2, an_fields() ) )['outcome'], 'an operator permitted on an instrument creates for an investigator' );
  assert_eq( 'SAVED', an_save( $db, 'carol', uuid(), null, an_body( 'create', uuid(), 3, an_fields() ) )['outcome'], 'carol creates her own' );
  $g = uuid();
  assert_eq( 'SAVED', an_save( $db, 'carol', uuid(), null, an_create_body( $g ) )['outcome'], 'carol creates for alice, as new_analyte allows' );
  assert_eq( array( array( 'personID' => 2 ) ), an_analyte( $g )['person'], 'the analyte is alice\'s' );
  assert_eq( 3, an_count( 'SELECT personID FROM analytePerson WHERE analyteID = 2' ), 'owner of A2 unchanged by the admin edit' );
}

function test_an_a_wrong_credential_and_an_unsupported_version_are_refused_before_any_work()
{
  an_seed();
  $db     = an_connect();
  $before = an_state();
  $p      = an_people()['alice'];
  $sets   = multi( $db, 'CALL save_analyte( ' . sql_literal( $db, $p[0] ) . ", 'wrong', 1, '" . uuid() . "', NULL, " . sql_literal( $db, an_json( an_create_body( uuid() ) ) ) . ' )' );
  assert_eq( 'NOT_PERMITTED', $sets[0][0]['outcome'], 'wrong credential' );
  // An unsupported version is refused before replay or mutation, even for a key that already committed
  $key  = uuid();
  $body = an_create_body( uuid() );
  assert_eq( 'SAVED', an_save( $db, 'alice', $key, null, $body )['outcome'] );
  $state = an_state();
  foreach ( array( 0, 2, 99 ) as $v )
    assert_eq( 'INCOMPATIBLE_CONTRACT', an_save( $db, 'alice', $key, null, $body, $v )['outcome'], "version $v" );
  assert_eq( 'INCOMPATIBLE_CONTRACT', an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ), 2 )['outcome'], 'version 2 on a new key' );
  assert_eq( $state, an_state(), 'no mutation and no replay by an unsupported version' );
  assert_true( $before !== $state, 'sanity' );
  $caps = an_call( $db, 'analyte_save_capabilities', 'alice', array() )[0];
  assert_eq( array( array( 'OK', 'save_analyte', 1 ), array( 'OK', 'save_analyte_in_import', 1 ) ),
             array_map( function ( $r ) { return array( $r['outcome'], $r['operation'], (int) $r['contract_version'] ); }, $caps ), 'supported pairs' );
  $bad = multi( $db, 'CALL analyte_save_capabilities( ' . sql_literal( $db, $p[0] ) . ", 'wrong' )" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'capabilities refuse a bad credential' );
}

// ---------------------------------------------------------------------------------------------
// Grants
// ---------------------------------------------------------------------------------------------

function test_an_the_execute_only_account_saves_and_cannot_write_directly()
{
  an_seed();
  $db = an_connect();
  $g  = uuid();
  $c  = an_save( $db, 'alice', uuid(), null, an_create_body( $g ) );
  assert_eq( 'SAVED', $c['outcome'], 'create under the allowlist' );
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), $c['revision'], an_edit_body( $g, array( 'vbar' => '0.7' ), array( an_pair( '280', '1' ) ) ) )['outcome'], 'edit under the allowlist' );

  $before = an_state();
  foreach ( array( 'INSERT INTO analyte ( analyteGUID ) VALUES ( UUID() )', 'UPDATE analyte SET description = \'x\'', 'DELETE FROM analyte',
                   'UPDATE analytePerson SET personID = 3', 'DELETE FROM analytePerson', 'DELETE FROM extinctionProfile',
                   'UPDATE extinctionProfile SET xml = \'x\'', 'DELETE FROM spectrum', 'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, an_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  $legacy = array( 'new_analyte' => array( uuid(), 'Protein', 'A', 1, 'x', '', 1, 0, 2 ), 'update_analyte' => array( 1, 'Protein', 'A', 1, 'x', '', 1, 0 ),
                   'set_nucleotide_info' => array( 3, 1, 0, 1, 0, 0, 0, 0, 0, 0 ), 'new_eprofile' => array( 1, 'Analyte', 'molarExtinction', '<x/>' ),
                   'new_spectrum' => array( 1, 'Analyte', 'Extinction', 280, 1 ) );
  foreach ( $legacy as $proc => $args )
    assert_eq( 1370, an_error_code( function () use ( $db, $proc, $args ) { an_call( $db, $proc, 'alice', $args ); } ), "$proc is refused (routine permission denied)" );
  assert_eq( 1370, an_error_code( function () use ( $db ) {
    an_call( $db, 'analyte_save_core', 'alice', array( 'standalone', 1, uuid(), null, an_json( an_create_body( uuid() ) ) ) ); } ), 'the shared body is not callable' );
  assert_eq( $before, an_state(), 'refused calls changed nothing' );
  // The shipped desktop principal can still call the legacy mutators (pre-cutover state)
  $legacyDb = an_connect( 'legacy' );
  assert_eq( 0, an_legacy( $legacyDb, 'set_nucleotide_info', array( 3, 1, 0, 1, 0, 0, 0, 0, 0, 0 ) ), 'the legacy account can still call the mutators' );
}

// ---------------------------------------------------------------------------------------------
// In-use rules and the lock order shared with the solution save and the delete
// ---------------------------------------------------------------------------------------------

function test_an_an_analyte_used_by_a_solution_can_be_edited_but_not_deleted()
{
  an_seed();
  $db     = an_connect();
  $before = an_state();
  assert_eq( 517, (int) an_call( $db, 'delete_analyte', 'alice', array( 1 ) )[0][0]['status'], 'delete refused while a solution uses it' );
  assert_eq( $before, an_state(), 'delete changed nothing' );
  $row = an_save( $db, 'alice', uuid(), an_rev( 1 ), an_edit_body( an_ids()['A1'], array( 'description' => 'edited in use', 'molecular_weight' => '999' ), array( an_pair( '280', '2' ) ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'the edit saves' );
  $after = an_state();
  assert_eq( $before['solution'], $after['solution'], 'the solution row is untouched' );
  assert_eq( $before['solutionAnalyte'], $after['solutionAnalyte'], 'its analyte link is untouched' );
  assert_eq( 1, an_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentID = 1 AND componentType = 'Analyte'" ), 'the analyte holds its new profile' );
  // An unused analyte is deleted with its owner link, profile and legacy spectrum, and then a save reports it missing
  assert_eq( 0, (int) an_call( $db, 'delete_analyte', 'alice', array( 3 ) )[0][0]['status'], 'delete of an unused analyte' );
  assert_eq( 0, an_count( 'SELECT COUNT(*) FROM analytePerson WHERE analyteID = 3' ) + an_count( "SELECT COUNT(*) FROM spectrum WHERE componentID = 3 AND componentType = 'Analyte'" ), 'owner link and spectrum rows are gone' );
  assert_eq( 'NOT_FOUND', an_save( $db, 'alice', uuid(), 1, an_edit_body( an_ids()['A3'], array( 'description' => 'x' ) ) )['outcome'], 'edit after delete' );
}

function test_an_an_analyte_edit_and_a_solution_save_on_the_same_analyte_do_not_deadlock()
{
  an_without_claim_trigger( function () {
    $ids = an_ids();
    for ( $round = 0; $round < 8; $round++ )
    {
      an_seed();
      $a   = an_connect();
      $b   = an_connect();
      $sol = array( 'intent' => 'create', 'solution_guid' => uuid(), 'owner_id' => 2,
                    'fields' => (object) array( 'description' => 'S-new', 'common_vbar20' => 0.73, 'storage_temp' => 4, 'notes' => 'n' ),
                    'constituents' => (object) array( 'buffer_guid' => $ids['B1'], 'upsert' => array( array( 'analyte_guid' => $ids['A1'], 'amount' => '0.5' ) ) ) );
      an_async( $a, an_save_sql( $a, 'alice', uuid(), an_rev( 1 ), an_edit_body( $ids['A1'], array( 'description' => "r$round" ), array( an_pair( '280', '1' ) ) ) ) );
      $p = an_people()['alice'];
      an_async( $b, 'CALL save_solution(' . implode( ', ', array_map( function ( $v ) use ( $b ) { return sql_literal( $b, $v ); },
                  array( $p[0], $p[1], 1, uuid(), null, an_json( $sol ) ) ) ) . ')' );
      $ra = an_reap( $a )[0];
      $rb = an_reap( $b )[0];
      assert_eq( array( 'SAVED', 'SAVED' ), array( $ra['outcome'], $rb['outcome'] ), "round $round: both complete, no deadlock" );
    }
  } );
}

function test_an_an_analyte_edit_and_a_delete_do_not_deadlock()
{
  an_without_claim_trigger( function () {
    $ids = an_ids();
    for ( $round = 0; $round < 8; $round++ )
    {
      an_seed();
      $a = an_connect();
      $b = an_connect();
      an_async( $a, an_save_sql( $a, 'carol', uuid(), an_rev( 2 ), an_body( 'edit', $ids['A2'], 3, array( 'description' => "r$round" ), array( an_pair( '280', '1' ) ) ) ) );
      $p = an_people()['carol'];
      an_async( $b, 'CALL delete_analyte(' . implode( ', ', array_map( function ( $v ) use ( $b ) { return sql_literal( $b, $v ); }, array( $p[0], $p[1], 2 ) ) ) . ')' );
      $ra = an_reap( $a )[0];
      $rb = an_reap( $b )[0];
      assert_true( in_array( $ra['outcome'], array( 'SAVED', 'NOT_FOUND' ), true ), "round $round: save outcome {$ra['outcome']}" );
      assert_eq( 0, (int) $rb['status'], "round $round: the delete completes" );
      assert_eq( 0, an_count( 'SELECT COUNT(*) FROM analyte WHERE analyteID = 2' ), "round $round: the analyte is gone" );
      assert_eq( 0, an_count( "SELECT COUNT(*) FROM extinctionProfile WHERE componentID = 2 AND componentType = 'Analyte' AND xml LIKE '%wavelength%'" ) , "round $round: no new profile outlives the delete" );
    }
  } );
}

// ---------------------------------------------------------------------------------------------
// Transaction mode and composition with an outer unit of work
// ---------------------------------------------------------------------------------------------

function test_an_the_standalone_entry_refuses_an_active_transaction()
{
  an_seed();
  $db = an_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) an_call( $db, 'delete_analyte', 'alice', array( 3 ) )[0][0]['status'], 'an earlier write in the caller\'s transaction' );
  $row = an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ) );
  assert_eq( 'TRANSACTION_ACTIVE', $row['outcome'], 'standalone refused before any write' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction was not ended' );
  $db->query( 'ROLLBACK' );
  assert_eq( 1, an_count( 'SELECT COUNT(*) FROM analyte WHERE analyteID = 3' ), 'the earlier write could still be rolled back' );
  assert_eq( 0, an_count( 'SELECT COUNT(*) FROM operationRecord' ), 'no operation record' );
  $row = an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ), 1, 'save_analyte_in_import' );
  assert_eq( 'TRANSACTION_REQUIRED', $row['outcome'], 'import refused without a transaction' );
  assert_eq( 3, an_count( 'SELECT COUNT(*) FROM analyte' ), 'still the three seed analytes' );
  $db->query( 'SET autocommit = 0' );
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ) )['outcome'], 'autocommit off, no active transaction' );
  $db->query( 'SET autocommit = 1' );
  assert_eq( 4, an_count( 'SELECT COUNT(*) FROM analyte' ), 'and it committed' );
}

function test_an_an_import_save_rolls_back_with_its_parent()
{
  an_seed();
  $db     = an_connect();
  $before = an_state();
  $db->query( 'SET @US3_COORDINATED = 1' );
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) an_call( $db, 'delete_analyte', 'alice', array( 3 ) )[0][0]['status'], 'an unrelated write in the outer action' );
  $row = an_save( $db, 'alice', uuid(), null, an_create_body( uuid(), array( 'extinction' => array( an_pair( '280', '1' ) ) ) ), 1, 'save_analyte_in_import' );
  assert_eq( 'SAVED', $row['outcome'], 'the import entry saves' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'it left the transaction open' );
  assert_eq( $before, an_state(), 'nothing is visible before the outer commit' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, an_state(), 'the analyte, profile, record, revision and the unrelated write are all gone' );

  // A failing child inside the import entry undoes only its own writes; the caller then rolls back the rest
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) an_call( $db, 'delete_analyte', 'alice', array( 3 ) )[0][0]['status'], 'unrelated write again' );
  an_arm( 'extinctionProfile', 1 );
  $fail = an_save( $db, 'alice', uuid(), null, an_create_body( uuid(), array( 'extinction' => array( an_pair( '280', '1' ) ) ) ), 1, 'save_analyte_in_import' );
  assert_eq( 'WRITE_FAILED', $fail['outcome'], 'child failure' );
  an_disarm();
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, an_state(), 'the outer rollback removes everything' );

  // And commit keeps it
  $db->query( 'START TRANSACTION' );
  $ok = an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ), 1, 'save_analyte_in_import' );
  assert_eq( 'SAVED', $ok['outcome'] );
  $db->query( 'COMMIT' );
  assert_eq( 4, an_count( 'SELECT COUNT(*) FROM analyte' ), 'committed by the caller' );
}

function test_an_every_write_is_attributed_to_the_verified_person()
{
  an_seed();
  $db   = an_connect();
  $conn = (int) q1( $db, 'SELECT CONNECTION_ID()' );
  $expected = array( array( 'operationRecord', 'I', 'claim' ), array( 'analyte', 'I', 'create_root' ), array( 'analytePerson', 'I', 'link_owner' ),
                     array( 'extinctionProfile', 'I', 'extinction' ),
                     array( 'analyte', 'U', 'touch_root' ), array( 'operationRecord', 'U', 'record' ) );
  $seq = function () { $r = an_obs(); return $r ? (int) end( $r )['seq'] : 0; };
  $check = function ( $label, $actor, $from ) use ( $conn, $expected ) {
    $rows = an_obs( "seq > $from" );
    assert_eq( $expected, array_map( function ( $r ) { return array( $r['tbl'], $r['op'], $r['stage'] ); }, $rows ), "$label: the write set is exactly the expected one" );
    foreach ( $rows as $r )
    {
      assert_eq( $actor, (int) $r['actor'], "$label: {$r['tbl']} {$r['op']} carries the verified person" );
      assert_eq( $conn, (int) $r['conn_id'], "$label: the connection" );
      assert_eq( 'us3t_an_app', $r['sql_login'], "$label: the SQL login is distinct from the person" );
    }
  };
  $ext = array( an_pair( '280', '1' ) );
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $from = $seq();
  $a    = an_save( $db, 'alice', uuid(), null, an_create_body( uuid(), array( 'extinction' => $ext ) ) );
  assert_eq( 'SAVED', $a['outcome'] );
  $check( 'alice', 2, $from );

  $db->query( 'SET @US3_ACTING_ID = 2' );
  $from = $seq();
  $c    = an_save( $db, 'carol', uuid(), null, an_body( 'create', uuid(), 3, an_fields(), $ext ) );
  assert_eq( 'SAVED', $c['outcome'], 'carol saves her own' );
  $check( 'carol', 3, $from );
  $reader = an_connect( 'reader' );
  assert_eq( array( 2, 3 ), array( (int) q1( $reader, "SELECT rowUpdatedBy FROM analyte WHERE analyteID = {$a['analyte_id']}" ),
                                   (int) q1( $reader, "SELECT rowUpdatedBy FROM analyte WHERE analyteID = {$c['analyte_id']}" ) ), 'stored attribution follows the verified person' );

  $from = $seq();
  $db->query( 'START TRANSACTION' );
  $i = an_save( $db, 'alice', uuid(), null, an_create_body( uuid(), array( 'extinction' => $ext ) ), 1, 'save_analyte_in_import' );
  assert_eq( 'SAVED', $i['outcome'] );
  $db->query( 'ROLLBACK' );
  $check( 'alice in an import', 2, $from );
  assert_eq( 0, an_count( "SELECT COUNT(*) FROM analyte WHERE analyteID = {$i['analyte_id']}" ), 'the rolled-back analyte is gone while its observation rows remain' );
  assert_eq( null, $db->query( 'SELECT @s1_verified_actor' )->fetch_row()[0], 'the mirror is cleared on exit' );
}

// ---------------------------------------------------------------------------------------------
// Invalid requests and typed refusals
// ---------------------------------------------------------------------------------------------

function test_an_invalid_requests_are_refused_without_a_write()
{
  an_seed();
  $db  = an_connect();
  $ids = an_ids();
  $rev = an_rev( 1 );
  $mut = function ( $base, $fn ) { $b = $base; $fn( $b ); return $b; };
  $create = an_create_body( uuid() );
  $edit   = an_edit_body( $ids['A1'], array( 'description' => 'n' ) );
  $raw    = function ( $body, $from, $to ) { return str_replace( $from, $to, an_json( $body ) ); };
  $fl = function ( $over ) { return (object) an_fields( $over ); };
  $ex = function ( $x ) use ( $mut, $create ) { return $mut( $create, function ( &$b ) use ( $x ) { $b['extinction'] = $x; } ); };
  $bad = array(
    'unknown top-level member'    => array( null, $mut( $create, function ( &$b ) { $b['extra'] = 1; } ) ),
    'missing member'              => array( null, $mut( $create, function ( &$b ) { unset( $b['fields'] ); } ) ),
    'missing extinction member'   => array( null, $mut( $create, function ( &$b ) { unset( $b['extinction'] ); } ) ),
    'unknown field'               => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'colour' => 'red' ) ); } ) ),
    'repeated field'              => array( null, $raw( $create, '"gradient_forming":0', '"gradient_forming":0,"gradient_forming":1' ) ),
    'create omits type'           => array( null, $mut( $create, function ( &$b ) { unset( $b['fields']->type ); } ) ),
    'create omits vbar'           => array( null, $mut( $create, function ( &$b ) { unset( $b['fields']->vbar ); } ) ),
    'create omits gradient'       => array( null, $mut( $create, function ( &$b ) { unset( $b['fields']->gradient_forming ); } ) ),
    'type not in the enum'        => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'type' => 'Carbohydrate' ) ); } ) ),
    'type in other case'          => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'type' => 'protein' ) ); } ) ),
    'type null'                   => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'type' => null ) ); } ) ),
    'sequence a number'           => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'sequence' => 5 ) ); } ) ),
    'sequence beyond TEXT'        => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'sequence' => str_repeat( 'A', 65536 ) ) ); } ) ),
    'description beyond TEXT'     => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'description' => str_repeat( 'é', 32768 ) ) ); } ) ),
    'vbar as number'              => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'vbar' => 0.73 ) ); } ) ),
    'vbar not decimal'            => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'vbar' => '0x10' ) ); } ) ),
    'vbar beyond FLOAT'           => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'vbar' => '1e39' ) ); } ) ),
    'molecular weight too long'   => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'molecular_weight' => '0.' . str_repeat( '1', 45 ) ) ); } ) ),
    'sodium beyond DOUBLE'        => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'sodium' => '1e999' ) ); } ) ),
    'calcium as number'           => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'calcium' => 1 ) ); } ) ),
    'flag as 2'                   => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'gradient_forming' => 2 ) ); } ) ),
    'flag as text'                => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'double_stranded' => 'yes' ) ); } ) ),
    'flag as boolean'             => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'complement' => true ) ); } ) ),
    'extinction an object'        => array( null, $ex( (object) array( 'wavelength' => '280', 'value' => '1' ) ) ),
    'extinction empty list'       => array( null, $ex( array() ) ),
    'extinction entry not object' => array( null, $ex( array( '280' ) ) ),
    'extinction extra member'     => array( null, $ex( array( array( 'wavelength' => '280', 'value' => '1', 'unit' => 'M' ) ) ) ),
    'extinction number as number' => array( null, $ex( array( array( 'wavelength' => 280, 'value' => '1' ) ) ) ),
    'extinction value as number'  => array( null, $ex( array( array( 'wavelength' => '280', 'value' => 1 ) ) ) ),
    'extinction not decimal'      => array( null, $ex( array( an_pair( '280', 'abc' ) ) ) ),
    'extinction beyond DOUBLE'    => array( null, $ex( array( an_pair( '280', '1e999' ) ) ) ),
    'extinction repeats a wavelength' => array( null, $ex( array( an_pair( '280', '1' ), an_pair( '280', '2' ) ) ) ),
    'extinction repeats by value' => array( null, $ex( array( an_pair( '280', '1' ), an_pair( '280.0', '2' ) ) ) ),
    'bad intent'                  => array( null, $mut( $create, function ( &$b ) { $b['intent'] = 'update'; } ) ),
    'bad GUID'                    => array( null, $mut( $create, function ( &$b ) { $b['analyte_guid'] = 'not-a-guid'; } ) ),
    'owner as text'               => array( null, $mut( $create, function ( &$b ) { $b['owner_id'] = '2'; } ) ),
    'not JSON'                    => array( null, '{"intent":' ),
    'JSON array'                  => array( null, '[]' ),
    'create with a revision'      => array( 5, $create ),
    'edit without a revision'     => array( null, $edit ),
    'edit that changes nothing'   => array( $rev, an_edit_body( $ids['A1'], array() ) ),
    'edit names another owner'    => array( $rev, an_body( 'edit', $ids['A1'], 3, array( 'description' => 'x' ) ) ),
  );
  foreach ( $bad as $label => $c )
  {
    $before = an_state();
    $row    = an_save( $db, 'alice', uuid(), $c[0], $c[1] );
    assert_eq( 'INVALID_PAYLOAD', $row['outcome'], $label );
    assert_eq( $before, an_state(), "$label: durable state unchanged" );
  }
  assert_eq( 'INVALID_PAYLOAD', an_save( $db, 'alice', 'not-a-key', null, $create )['outcome'], 'bad request key' );

  $typed = array(
    'duplicate GUID on create' => array( null, an_create_body( $ids['A1'] ), 'DUPLICATE_GUID' ),
    'duplicate GUID by case'   => array( null, an_create_body( strtoupper( $ids['A1'] ) ), 'DUPLICATE_GUID' ),
    'edit of a missing analyte' => array( $rev, an_edit_body( uuid(), array( 'description' => 'x' ) ), 'NOT_FOUND' ),
    'stale revision'           => array( $rev - 1, an_edit_body( $ids['A1'], array( 'description' => 'x' ) ), 'STALE_REVISION' ),
  );
  foreach ( $typed as $label => $c )
  {
    $before = an_state();
    assert_eq( $c[2], an_save( $db, 'alice', uuid(), $c[0], $c[1] )['outcome'], $label );
    assert_eq( $before, an_state(), "$label: durable state unchanged" );
  }
}

function test_an_values_the_columns_accept_are_accepted()
{
  an_seed();
  $db    = an_connect();
  $long  = str_repeat( 'x', 65535 );
  $multi = str_repeat( 'é', 20000 );
  $cases = array(
    'longest sequence'      => array( 'sequence', $long ),
    'longest description'   => array( 'description', $long ),
    'multibyte description' => array( 'description', $multi ),
    'empty description'     => array( 'description', '' ),
    'empty sequence'        => array( 'sequence', '' ),
    'negative vbar'         => array( 'vbar', '-0.5' ),
    'zero molecular weight' => array( 'molecular_weight', '0' ),
    'large molecular weight' => array( 'molecular_weight', '5e9' ),
    'large FLOAT'           => array( 'vbar', '3.4e38' ),
    'small FLOAT'           => array( 'vbar', '1e-30' ),
    'large DOUBLE ion'      => array( 'sodium', '1.7e308' ),
    'negative ion'          => array( 'calcium', '-2.5' ),
    'ions on a protein'     => array( 'magnesium', '0.5' ),
  );
  foreach ( $cases as $label => $c )
  {
    $g = uuid();
    $r = an_save( $db, 'alice', uuid(), null, an_body( 'create', $g, 2, an_fields( array( $c[0] => $c[1] ) ) ) );
    assert_eq( 'SAVED', $r['outcome'], $label );
    $a = an_analyte( $g )['analyte'];
    $col = array( 'molecular_weight' => 'mw_e', 'vbar' => 'vbar_e', 'sodium' => 'sodium', 'calcium' => 'calcium', 'magnesium' => 'magnesium' )[ $c[0] ] ?? $c[0];
    if ( in_array( $c[0], array( 'sequence', 'description' ), true ) )
      assert_eq( $c[1], $a[ $col ], "$label stored" );
    elseif ( in_array( $c[0], array( 'vbar', 'molecular_weight' ), true ) )
      assert_f32_an( $c[1], $a[ $col ], "$label stored" );
    else
      assert_eq( (float) $c[1], (float) $a[ $col ], "$label stored" );
  }
  // A long extinction profile
  $ext = array();
  for ( $w = 200; $w <= 1100; $w++ )
    $ext[] = an_pair( (string) $w, (string) ( $w / 10 ) );
  $g = uuid();
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), null, an_create_body( $g, array( 'extinction' => $ext ) ) )['outcome'], 'a profile of 901 wavelengths' );
  assert_eq( 901, preg_match_all( '/<extinction /', an_analyte( $g )['profile'][0]['xml'] ), 'every pair is stored' );
}

function test_an_a_zero_extinction_value_and_a_negative_wavelength_are_kept()
{
  an_seed();
  $db = an_connect();
  $g  = uuid();
  $r  = an_save( $db, 'alice', uuid(), null, an_create_body( $g, array( 'extinction' => array( an_pair( '280', '0' ), an_pair( '-1', '-2.5' ) ) ) ) );
  assert_eq( 'SAVED', $r['outcome'] );
  $xml = an_analyte( $g )['profile'][0]['xml'];
  assert_true( strpos( $xml, 'wavelength="280" value="0"' ) !== false && strpos( $xml, 'wavelength="-1" value="-2.5"' ) !== false, 'zero and negative values stored as given' );
}

function test_an_the_request_digest_does_not_depend_on_group_concat_max_len()
{
  an_seed();
  $up = array();
  for ( $i = 200; $i < 260; $i++ )
    $up[] = an_pair( (string) $i, '1' );
  $db = an_connect();
  $db->query( 'SET SESSION group_concat_max_len = 100' );
  $key  = uuid();
  $guid = uuid();
  $mk   = function ( $list ) use ( $guid ) { return an_create_body( $guid, array( 'extinction' => $list ) ); };
  $one  = an_save( $db, 'alice', $key, null, $mk( $up ) );
  assert_eq( 'SAVED', $one['outcome'], 'save' );
  $state = an_state();
  $l2 = $up; $l2[59]['value'] = '2';
  assert_eq( 'KEY_CONFLICT', an_save( $db, 'alice', $key, null, $mk( $l2 ) )['outcome'], 'a change in the last pair is a conflict' );
  $l3 = $up; $l3[0]['value'] = '2';
  assert_eq( 'KEY_CONFLICT', an_save( $db, 'alice', $key, null, $mk( $l3 ) )['outcome'], 'a change in the first pair is a conflict' );
  assert_eq( 'KEY_CONFLICT', an_save( $db, 'alice', $key, null, $mk( array_slice( $up, 0, 59 ) ) )['outcome'], 'a shorter list is a conflict' );
  assert_eq( 'REPLAYED', an_save( $db, 'alice', $key, null, $mk( $up ) )['outcome'], 'the original request still replays' );
  assert_eq( $state, an_state(), 'stored state unchanged by the conflicts' );
}

// ---------------------------------------------------------------------------------------------
// A real deadlock inside an import ends the whole transaction
// ---------------------------------------------------------------------------------------------

function test_an_a_deadlock_in_an_import_reports_transaction_lost_and_leaves_the_connection_clean()
{
  $ids = an_ids();
  for ( $attempt = 0; $attempt < 6; $attempt++ )
  {
    an_seed();
    $a = an_connect();
    $x = an_connect( 'fixture' );
    $a->query( 'SET @US3_COORDINATED = 7' );
    $a->query( 'SET @US3_ACTING_ID = 2' );
    $x->query( 'START TRANSACTION' );
    // Make X the heavier transaction, so InnoDB picks the importer as the victim; a MyISAM write counts too
    $x->query( "INSERT INTO an_obs ( conn_id, sql_login, tbl, op ) VALUES ( 0, 'competitor', 'none', 'I' )" );
    $x->query( "UPDATE extinctionProfile SET xml = CONCAT( xml, ' ' ) WHERE componentID = 3 AND componentType = 'Analyte'" );
    for ( $i = 0; $i < 200; $i++ )
      $x->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'weight$i' )" );

    $a->query( 'START TRANSACTION' );
    // The save locks analyte 3, then waits for X on its profile row
    an_async( $a, an_save_sql( $a, 'alice', uuid(), an_rev( 3 ), an_edit_body( $ids['A3'], array( 'description' => 'dl' ),
              array( an_pair( '280', '1' ) ) ), 'save_analyte_in_import' ) );
    usleep( 1000000 );
    $dead = false;
    try
    {
      $x->query( 'SELECT analyteID FROM analyte WHERE analyteID = 3 FOR UPDATE' );   // closes the cycle
    }
    catch ( mysqli_sql_exception $e )
    {
      $dead = true;
    }
    $rows = an_reap( $a );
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
    assert_eq( 0, an_count( 'SELECT COUNT(*) FROM operationRecord' ), 'nothing committed' );
    an_clear_obs();
    $a->query( 'SET @US3_ACTING_ID = NULL' );
    $row = an_save( $a, 'carol', uuid(), null, an_body( 'create', uuid(), 3, an_fields() ) );
    assert_eq( 'SAVED', $row['outcome'], 'the next person saves on the same connection' );
    foreach ( an_obs() as $o )
      assert_eq( 3, (int) $o['actor'], "{$o['tbl']} {$o['op']} carries the new person" );
    return;
  }
  throw new TestFailure( 'could not make the importer the deadlock victim in 6 attempts (last: ' . ( $why ?? '?' ) . ')' );
}

// ---------------------------------------------------------------------------------------------
// Create owner: the same decision as new_analyte, which only verifies the caller
// ---------------------------------------------------------------------------------------------

function test_an_create_owner_decision_equals_new_analyte()
{
  an_seed();
  $db     = an_connect();
  $legacy = an_connect( 'legacy' );
  list( $n, $accepted ) = compare_create_decisions( array( 'alice', 'carol', 'admin', 'oper', 'zero' ), array( 2, 3, 4, 99 ),
    function ( $who, $owner ) use ( $legacy ) {
      return (int) an_call( $legacy, 'new_analyte', $who, array( uuid(), 'Protein', 'ACDEFGHIKL', 0.73, 'Legacy', '280/1.5', 12345.5, 0, $owner ) )[0][0]['status'];
    },
    function ( $who, $owner ) use ( $db ) {
      return an_save( $db, $who, uuid(), null, an_body( 'create', uuid(), $owner, an_fields() ) )['outcome'];
    } );
  assert_eq( 20, $n, 'the whole matrix ran' );
  assert_eq( 12, $accepted, 'four verified callers, including an operator, may create for each of the three people' );
}

// ---------------------------------------------------------------------------------------------
// Revision read: the value save_analyte expects, with the access of get_analyte_info
// ---------------------------------------------------------------------------------------------

function an_revision_read( $db, $who, $id, $password = null )
{
  $p = an_people()[ $who ];
  return multi( $db, 'CALL get_analyte_revision( ' . sql_literal( $db, $p[0] ) . ', ' . sql_literal( $db, $password ?? $p[1] ) . ", $id )" )[0][0];
}

function test_an_get_analyte_revision_follows_get_analyte_info_access()
{
  an_seed();
  $db     = an_connect();
  $legacy = an_connect( 'legacy' );
  $n      = 0;
  // A1 and A3 are alice's, A2 is carol's
  foreach ( array( 'alice', 'carol', 'admin', 'oper', 'zero' ) as $who )
    foreach ( array( 1, 2, 3 ) as $id )
    {
      $sets = an_call( $legacy, 'get_analyte_info', $who, array( $id ) );
      $info = (int) $sets[0][0]['status'] === 0 && count( $sets ) > 1 ? 0 : 1;
      $row  = an_revision_read( $db, $who, $id );
      assert_eq( $info === 0 ? 'OK' : 'NOT_PERMITTED', $row['outcome'], "$who reads analyte $id as get_analyte_info allows" );
      assert_eq( $info === 0 ? an_rev( $id ) : null, $row['revision'] === null ? null : (int) $row['revision'], "$who reads analyte $id: the stored revision only when allowed" );
      $n++;
    }
  assert_eq( 15, $n, 'the whole matrix ran' );
  assert_eq( 'NOT_FOUND', an_revision_read( $db, 'alice', 99 )['outcome'], 'no such analyte' );
  assert_eq( 'NOT_PERMITTED', an_revision_read( $db, 'alice', 1, 'wrong' )['outcome'], 'bad credential' );
  assert_eq( 'NOT_PERMITTED', an_revision_read( $db, 'alice', 99, 'wrong' )['outcome'], 'bad credential on a missing analyte' );
}

function test_an_the_revision_read_is_the_revision_the_next_edit_expects()
{
  an_seed();
  $db   = an_connect();
  $ids  = an_ids();
  $rev  = (int) an_revision_read( $db, 'alice', 1 )['revision'];
  $edit = an_save( $db, 'alice', uuid(), $rev, an_edit_body( $ids['A1'], array( 'description' => 'first' ) ) );
  assert_eq( 'SAVED', $edit['outcome'], 'an edit at the read revision' );
  assert_eq( (int) $edit['revision'], (int) an_revision_read( $db, 'alice', 1 )['revision'], 'the read after the save equals the save result' );
  assert_eq( 'STALE_REVISION', an_save( $db, 'alice', uuid(), $rev, an_edit_body( $ids['A1'], array( 'description' => 'second' ) ) )['outcome'], 'the earlier revision is stale' );
  $again = (int) an_revision_read( $db, 'alice', 1 )['revision'];
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), $again, an_edit_body( $ids['A1'], array( 'description' => 'second' ) ) )['outcome'], 'an edit at the re-read revision' );
}
