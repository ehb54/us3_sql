<?php
// Instruments, labs and reference data: who may read and change them, what blocks a delete, and the audit of
// every change. Builds on the account fixture (accounts 101..108: level 0,1,2,3,4,5,9,0) and the access helpers.

// Fixture IDs: labs 9001 (in use) and 9002 (empty); rotors 9001 (in use) and 9002 (unused); calibrations 9001
// (rotor 9001) and 9002 (rotor 9002); instruments 9001 (permit 103, lab 9001) and 9002 (unused).
function hw_fixture()
{
  access_reset();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  // Only the rows this file adds (IDs from 9000), so the seed rows other tests rely on stay
  foreach ( array( 'experiment' => 'experimentID', 'protocol' => 'protocolID', 'referenceScan' => 'ID', 'rotorCalibration' => 'rotorCalibrationID',
                   'radialCalibration' => 'radialCalID', 'rotor' => 'rotorID', 'abstractRotor' => 'abstractRotorID',
                   'instrument' => 'instrumentID', 'lab' => 'labID' ) as $t => $key )
    $root->query( "DELETE FROM $t WHERE $key >= 9000" );
  $root->query( 'DELETE FROM permits WHERE personID >= 101' );
  $root->query( "INSERT INTO lab ( labID, labGUID, name, building, room ) VALUES
                 ( 9001, '" . uuid() . "', 'Lab 1', 'B1', 'R1' ), ( 9002, '" . uuid() . "', 'Lab 2', 'B2', 'R2' )" );
  $root->query( "INSERT INTO abstractRotor ( abstractRotorID, abstractRotorGUID, name ) VALUES ( 9001, 'a0000000-0000-4000-8000-000000009001', 'AN60' )" );
  $root->query( "INSERT INTO rotor ( rotorID, abstractRotorID, labID, rotorGUID, name ) VALUES
                 ( 9001, 9001, 9001, '" . uuid() . "', 'rotor 1' ), ( 9002, 9001, 9001, '" . uuid() . "', 'rotor 2' )" );
  $root->query( "INSERT INTO rotorCalibration ( rotorCalibrationID, rotorID, rotorCalibrationGUID, label ) VALUES
                 ( 9001, 9001, '" . uuid() . "', 'cal 1' ), ( 9002, 9002, '" . uuid() . "', 'cal 2' )" );
  $root->query( "INSERT INTO instrument ( instrumentID, labID, name, serialNumber, optimaHost, optimaDBusername, optimaDBpassw ) VALUES
                 ( 9001, 9001, 'inst 1', 'S1', 'optima.example.org', 'optuser', ENCODE( 's3cret', 'secretOptimaDB' ) ),
                 ( 9002, 9001, 'inst 2', 'S2', NULL, NULL, NULL )" );
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 9001 )' );
  $root->query( "INSERT INTO referenceScan ( ID, instrumentID, personID, type, experimentIDs, referenceTime, nWavelength, nPoints, startWavelength, stopWavelength, data )
                 VALUES ( 9001, 9001, 103, 'RA', '1', '2026-01-01', 10, 10, 200, 300, 'abc' )" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->close();
}

// Rows of a table among those this file owns or adds (IDs from 9000)
function hw_count( $table, $key )
{
  return (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM $table WHERE $key >= 9000" );
}

// Runs a desktop procedure as a person and returns every result set
function hw( $proc, $who, $args = array() )
{
  $db  = connect( 'app' );
  $all = array_merge( array( acct_guid( $who ), acct_pw( $who ) ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")" );
}

// The status the procedure reported, or null when it returned none
function hw_status( $sets )
{
  foreach ( $sets as $set )
    if ( isset( $set[0] ) && array_key_exists( 'status', $set[0] ) )
      return (int) $set[0]['status'];
  return null;
}

// Refused for the caller's level: not verified (104, 103) or not permitted (201), or no status at all
function hw_refused( $sets )
{
  $s = hw_status( $sets );
  return $s === null || in_array( $s, array( 103, 104, 201 ), true );
}

function hw_fn( $fn, $who, $args = array() )
{
  $db  = connect( 'app' );
  $all = array_merge( array( acct_guid( $who ), acct_pw( $who ) ), $args );
  return (int) q1( $db, "SELECT $fn(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")" );
}

function hw_audit( $where = '1' )
{
  return q( connect( 'app' ), "SELECT action, actor_personID, target_type, target_id, old_values, new_values
                               FROM access_audit WHERE $where ORDER BY auditID" );
}

// Makes person 102 (stored level 1) a member of a level 3 group
function hw_group_level_3()
{
  access_entitle();
  $g = (int) acall( 'access_group_create', 105, array( 'Hardware managers', '', 3 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'member added' );
}

// Level of each fixture person for the two floors
function hw_levels()
{
  return array( 101 => 0, 102 => 1, 103 => 2, 104 => 3, 105 => 4, 106 => 5, 107 => 9, 108 => 0 );
}

function hw_reads()
{
  return array(
    array( 'get_rotor_names', array( 9001 ) ), array( 'get_rotor_info', array( 9001 ) ),
    array( 'get_abstractRotor_names', array() ), array( 'get_abstractRotor_info', array( 9001 ) ),
    array( 'get_rotor_calibration_profiles', array( 9001 ) ), array( 'get_rotor_calibration_info', array( 9001 ) ),
    array( 'get_lab_names', array() ), array( 'get_lab_info', array( 9001 ) ),
    array( 'get_instrument_names', array( 9001 ) ), array( 'get_instrument_info', array( 9001 ) ),
    array( 'get_instrument_info_new', array( 9001 ) ), array( 'get_operator_names', array( 9001 ) ),
    array( 'get_abstractCenterpiece_names', array() ), array( 'get_radialcal_info', array( 99999 ) ),
    array( 'get_referenceScan_info', array() ), array( 'download_referenceScanData', array( 9001 ) ),
  );
}

function hw_read_functions()
{
  return array( array( 'count_rotors', array( 9001 ) ), array( 'count_labs', array() ), array( 'count_instruments', array( 9001 ) ),
                array( 'count_rotor_calibrations', array( 9001 ) ) );
}

// Each writer as [procedure, arguments for the nth call, true when the call needs only level 3]
function hw_writers()
{
  return array(
    'add_rotor' => function ( $n ) { return array( 'add_rotor', array( 9001, 'a0000000-0000-4000-8000-000000009001', 9001, uuid(), "new rotor $n", 'SN' ) ); },
    'add_rotor_calibration' => function ( $n ) { return array( 'add_rotor_calibration', array( 9001, uuid(), 'rep', 1.5, 2.5, 3.5, -1, "cal $n" ) ); },
    'replace_rotor_calibration' => function ( $n ) { return array( 'replace_rotor_calibration', array( 9001, 9002 ) ); },
    'delete_rotor_calibration' => function ( $n ) { return array( 'delete_rotor_calibration', array( 9002 ) ); },
    'delete_rotor' => function ( $n ) { return array( 'delete_rotor', array( 9002 ) ); },
    'add_instrument' => function ( $n ) { return array( 'add_instrument', array( "plain $n", 'S', 9001 ) ); },
    'add_instrument_new' => function ( $n ) { return array( 'add_instrument_new', array( "optima $n", 'S', 9001, 'host', 4080, 'db', 'user', 'secret-pw', 'UV/visible', 'UV/visible', '(not installed)', 280, 'ab', 4081 ) ); },
    'update_instrument' => function ( $n ) { return array( 'update_instrument', array( 9002, 1 ) ); },
    'update_instrument_new' => function ( $n ) { return array( 'update_instrument_new', array( 9002, 'inst 2b', 'S2', 9001, 'host', 4080, 'db', 'user', 'pw', 'UV/visible', 'UV/visible', '(not installed)', 280, 'ab', 4081 ) ); },
    'update_instrument_set_selected' => function ( $n ) { return array( 'update_instrument_set_selected', array( 'inst 1' ) ); },
    'update_instrument_set_unselected' => function ( $n ) { return array( 'update_instrument_set_unselected', array( 'inst 1' ) ); },
    'update_instrument_select_by_id' => function ( $n ) { return array( 'update_instrument_select_by_id', array( 9002 ) ); },
    'delete_instrument' => function ( $n ) { return array( 'delete_instrument', array( 9002 ) ); },
    'add_radialcal' => function ( $n ) { return array( 'add_radialcal', array( uuid(), 3000, 9001 ) ); },
    'decode_instrument_passw' => function ( $n ) { return array( 'decode_instrument_passw', array( 9001 ) ); },
    'get_instrument_selected' => function ( $n ) { return array( 'get_instrument_selected', array( 1 ) ); },
    'get_info_for_referenceScan' => function ( $n ) { return array( 'get_info_for_referenceScan', array( 'run-x' ) ); },
    'new_referenceScanRecord' => function ( $n ) { return array( 'new_referenceScanRecord', array( 9001, 103, 'RA', "exp-$n", '2026-02-01', 5, 5, 200, 300 ) ); },
    'upload_referenceScanData' => function ( $n ) { return array( 'upload_referenceScanData', array( 9001, 'abc', md5( 'abc' ) ) ); },
    'clear_referenceScanRecord' => function ( $n ) { return array( 'clear_referenceScanRecord', array( 9001 ) ); },
  );
}

function test_hardware_reads_are_open_to_levels_2_to_5_only()
{
  hw_fixture();
  foreach ( hw_levels() as $who => $level )
  {
    $expect = $level >= 2;
    foreach ( hw_reads() as $r )
      assert_eq( ! $expect, hw_refused( hw( $r[0], $who, $r[1] ) ), "$r[0] as level $level" );
    foreach ( hw_read_functions() as $r )
      assert_eq( $expect ? 1 : 0, hw_fn( $r[0], $who, $r[1] ) > 0 ? 1 : 0, "$r[0] as level $level" );
  }

  // A level 1 person whose level 3 comes only from a group reads as level 3 while the entitlement is valid
  hw_group_level_3();
  foreach ( hw_reads() as $r )
    assert_eq( false, hw_refused( hw( $r[0], 102, $r[1] ) ), "$r[0] through a group" );
  access_entitle( -3, -1 );
  foreach ( hw_reads() as $r )
    assert_eq( true, hw_refused( hw( $r[0], 102, $r[1] ) ), "$r[0] after the entitlement ended" );
}

function test_hardware_writes_need_level_3_and_the_catalog_actions_hold()
{
  foreach ( hw_levels() as $who => $level )
  {
    hw_fixture();
    $n = 0;
    foreach ( hw_writers() as $name => $make )
    {
      list( $proc, $args ) = $make( ++$n );
      $sets = hw( $proc, $who, $args );
      if ( $level >= 3 )
        assert_eq( false, hw_refused( $sets ), "$name as level $level" );
      else
        assert_eq( true, hw_refused( $sets ), "$name as level $level is refused" );
    }
    if ( $level < 3 )
    {
      assert_eq( array(), hw_audit(), "a refused change leaves no audit row (level $level)" );
      assert_eq( 2, hw_count( 'instrument', 'instrumentID' ), 'nothing was added or deleted' );
    }
  }

  // Group-only level 3 changes hardware, and stored level 1 again once the entitlement ends
  hw_fixture();
  hw_group_level_3();
  assert_eq( 0, hw_status( hw( 'add_instrument', 102, array( 'by group', 'S', 9001 ) ) ), 'through a group' );
  access_entitle( -3, -1 );
  assert_eq( true, hw_refused( hw( 'add_instrument', 102, array( 'after expiry', 'S', 9001 ) ) ), 'after the entitlement ended' );
}

function test_level_5_keeps_the_superuser_scope_on_hardware()
{
  hw_fixture();
  $n = 0;
  foreach ( array( 105, 106, 107 ) as $who )
  {
    foreach ( hw_reads() as $r )
      assert_eq( false, hw_refused( hw( $r[0], $who, $r[1] ) ), "$r[0] as $who" );
    foreach ( hw_writers() as $name => $make )
    {
      list( $proc, $args ) = $make( ++$n );
      assert_eq( false, hw_refused( hw( $proc, $who, $args ) ), "$name as $who" );
    }
    assert_eq( 0, hw_status( hw( 'add_lab', $who, array( uuid(), "Lab by $who", 'B', 'R' ) ) ), "add_lab as $who" );
    assert_eq( 0, (int) acall( 'lab_create', $who, array( uuid(), "Lab token $who", 'B', 'R' ) )[0][0]['status'], "lab_create as $who" );
  }
}

function test_lab_changes_need_level_4_and_level_3_and_0_are_refused()
{
  hw_fixture();
  // add_lab was open to level 3; it now needs level 4 (levels 0 and 3 lose lab access)
  foreach ( array( 101 => false, 102 => false, 103 => false, 104 => false, 105 => true, 106 => true, 107 => true ) as $who => $ok )
  {
    $sets = hw( 'add_lab', $who, array( uuid(), "lab $who", 'B', 'R' ) );
    if ( $ok )
      assert_eq( 0, hw_status( $sets ), "add_lab as $who" );
    else
      assert_eq( true, hw_refused( $sets ), "add_lab as $who is refused" );
  }
  assert_eq( 5, hw_count( 'lab', 'labID' ), 'only the three permitted creations (105, 106, 107) added a lab to the two fixture labs' );
}

function test_lab_token_procedures_are_for_levels_4_and_5_and_audited()
{
  hw_fixture();
  $labs = function () { return hw_count( 'lab', 'labID' ); };
  foreach ( array( 101, 102, 103, 104, 108 ) as $who )
  {
    assert_eq( 201, astatus( 'lab_create', $who, array( uuid(), 'no', 'B', 'R' ) ), "lab_create as $who" );
    assert_eq( 201, astatus( 'lab_update', $who, array( 9002, 'no', 'B', null ) ), "lab_update as $who" );
    assert_eq( 201, astatus( 'lab_delete', $who, array( 9002 ) ), "lab_delete as $who" );
  }
  assert_eq( 201, astatus( 'lab_create', null, array( uuid(), 'no', 'B', 'R' ) ), 'no token' );
  assert_eq( 201, (int) multi( connect( 'app' ), "CALL lab_create( '" . token_for( 105, -1 ) . "', '" . uuid() . "', 'x', 'B', 'R' )" )[0][0]['status'], 'an expired token' );
  assert_eq( 2, $labs(), 'nothing changed' );
  assert_eq( array(), hw_audit(), 'refusals are not audited' );

  $r = acall( 'lab_create', 105, array( 'b0000000-0000-4000-8000-000000000001', 'New Lab', 'Bldg', 'Rm' ) );
  assert_eq( 0, (int) $r[0][0]['status'] );
  $new = (int) $r[0][0]['labID'];
  assert_true( $new > 0, 'the new lab ID is returned' );
  assert_eq( 'Bldg', q1( connect( 'app' ), "SELECT building FROM lab WHERE labID = $new" ) );
  assert_eq( 204, astatus( 'lab_create', 105, array( 'not-a-guid', 'x', 'B', 'R' ) ), 'a malformed GUID' );
  assert_eq( 402, astatus( 'lab_create', 105, array( 'b0000000-0000-4000-8000-000000000001', 'dup', 'B', 'R' ) ), 'a duplicate GUID' );

  assert_eq( 0, astatus( 'lab_update', 106, array( $new, 'Renamed', 'Bldg2', null ) ) );
  $row = q( connect( 'app' ), "SELECT name, building, room FROM lab WHERE labID = $new" )[0];
  assert_eq( array( 'name' => 'Renamed', 'building' => 'Bldg2', 'room' => 'Rm' ), $row, 'a NULL room is left as it was' );
  assert_eq( 505, astatus( 'lab_update', 106, array( 99999, 'x', 'y', null ) ), 'a missing lab' );

  $d = acall( 'lab_delete', 105, array( $new ) );
  assert_eq( 0, (int) $d[0][0]['status'] );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM lab WHERE labID = $new" ), 'the empty lab is deleted' );
  assert_eq( 505, astatus( 'lab_delete', 105, array( $new ) ), 'deleting it again' );

  $a = hw_audit( "target_type = 'lab'" );
  assert_eq( array( 'LAB_CREATE', 'LAB_UPDATE', 'LAB_DELETE' ), array_column( $a, 'action' ) );
  assert_eq( array( 105, 106, 105 ), array_map( 'intval', array_column( $a, 'actor_personID' ) ), 'the token actor is recorded' );
  assert_eq( 'Rm', json_decode( $a[1]['old_values'], true )['room'] );
  assert_eq( 'Renamed', json_decode( $a[1]['new_values'], true )['name'] );
}

function test_a_lab_with_dependents_is_refused_and_nothing_cascades()
{
  hw_fixture();
  $app = connect( 'app' );
  $d = acall( 'lab_delete', 105, array( 9001 ) );
  assert_eq( 566, (int) $d[0][0]['status'], 'lab 9001 has instruments and rotors' );
  assert_eq( 'instrument:2,rotor:2', $d[0][0]['dependents'] );
  assert_eq( 2, hw_count( 'instrument', 'instrumentID' ), 'the instruments stay' );
  assert_eq( 2, hw_count( 'rotor', 'rotorID' ), 'the rotors stay' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM lab WHERE labID = 9001' ) );
  // An experiment alone blocks it too
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( "INSERT INTO experiment ( experimentID, runID, labID, instrumentID, dateBegin ) VALUES ( 9701, 'r1', 9002, 9001, CURDATE() )" );
  assert_eq( 'experiment:1', acall( 'lab_delete', 105, array( 9002 ) )[0][0]['dependents'] );
  assert_eq( array(), hw_audit( "action = 'LAB_DELETE'" ), 'a refusal is not audited' );

  // A session that is adding an instrument to the lab holds the lab's rows: the delete waits, then sees it
  $root->query( 'DELETE FROM experiment WHERE experimentID >= 9000' );
  $writer = connect( 'app' );
  $writer->query( 'START TRANSACTION' );
  $writer->query( "INSERT INTO instrument ( labID, name ) VALUES ( 9002, 'late' )" );
  $deleter = connect( 'app' );
  $deleter->query( 'SET SESSION innodb_lock_wait_timeout = 1' );
  $waited = false;
  try
  {
    multi( $deleter, "CALL lab_delete( '" . token_for( 105 ) . "', 9002 )" );
  }
  catch ( mysqli_sql_exception $e )
  {
    $waited = true;
  }
  assert_true( $waited, 'the delete waits for the session that is adding a dependent' );
  $writer->query( 'COMMIT' );
  assert_eq( 566, (int) acall( 'lab_delete', 105, array( 9002 ) )[0][0]['status'], 'once committed the dependent blocks it' );
  assert_eq( 1, (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM instrument WHERE name = 'late'" ), 'the instrument stayed' );
  $root->close();
}

function hw_exp( $id, $extra )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $cols = array_merge( array( 'experimentID' => $id, 'runID' => "'r$id'", 'instrumentID' => 9002, 'dateBegin' => 'CURDATE()' ), $extra );
  $root->query( 'INSERT INTO experiment ( ' . implode( ', ', array_keys( $cols ) ) . ' ) VALUES ( ' . implode( ', ', $cols ) . ' )' );
  $root->close();
}

function test_a_hardware_delete_names_every_dependent_and_removes_nothing()
{
  hw_fixture();
  $app = connect( 'app' );
  $keys  = array( 'rotor' => 'rotorID', 'rotorCalibration' => 'rotorCalibrationID', 'instrument' => 'instrumentID' );
  $count = function ( $t ) use ( $keys ) { return hw_count( $t, $keys[ $t ] ); };
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );

  // Rotor: an experiment, a saved protocol, and an experiment that uses one of its calibrations
  hw_exp( 9701, array( 'rotorID' => 9002 ) );
  $r = hw( 'delete_rotor', 104, array( 9002 ) );
  assert_eq( 513, hw_status( $r ), 'a rotor an experiment uses' );
  assert_eq( 'experiment:1', q1( $app, "SELECT us3_hardware_dependents( 'rotor', 9002 )" ) );
  $root->query( 'DELETE FROM experiment WHERE experimentID >= 9000' );
  $root->query( "INSERT INTO protocol ( protocolID, protocolGUID, description, xml, optimaHost, rotorID ) VALUES ( 9801, '" . uuid() . "', 'p', '<x/>', 'h', 9002 )" );
  assert_eq( 513, hw_status( hw( 'delete_rotor', 104, array( 9002 ) ) ), 'a rotor a saved protocol names' );
  assert_eq( 'protocol:1', q1( $app, "SELECT us3_hardware_dependents( 'rotor', 9002 )" ) );
  $root->query( 'DELETE FROM protocol WHERE protocolID >= 9000' );
  hw_exp( 9702, array( 'rotorCalibrationID' => 9002 ) );
  assert_eq( 513, hw_status( hw( 'delete_rotor', 104, array( 9002 ) ) ), 'a rotor whose calibration an experiment uses' );
  assert_eq( 'calibrationExperiment:1', q1( $app, "SELECT us3_hardware_dependents( 'rotor', 9002 )" ) );
  assert_eq( 2, $count( 'rotor' ), 'no rotor was deleted' );
  assert_eq( 2, $count( 'rotorCalibration' ), 'and no calibration' );

  // Calibration
  assert_eq( 512, hw_status( hw( 'delete_rotor_calibration', 104, array( 9002 ) ) ), 'a calibration an experiment uses' );
  assert_eq( 'experiment:1', q1( $app, "SELECT us3_hardware_dependents( 'calibration', 9002 )" ) );
  assert_eq( 2, $count( 'rotorCalibration' ) );
  $root->query( 'DELETE FROM experiment WHERE experimentID >= 9000' );

  // Instrument: experiment, permit, reference scan, each on its own
  hw_exp( 9703, array( 'instrumentID' => 9002 ) );
  assert_eq( 553, hw_status( hw( 'delete_instrument', 104, array( 9002 ) ) ), 'an instrument an experiment uses' );
  $root->query( 'DELETE FROM experiment WHERE experimentID >= 9000' );
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 9002 ), ( 104, 9002 )' );
  assert_eq( 553, hw_status( hw( 'delete_instrument', 104, array( 9002 ) ) ), 'an instrument with permits (4.2 deleted it and left the permits)' );
  assert_eq( 'permit:2', q1( $app, "SELECT us3_hardware_dependents( 'instrument', 9002 )" ) );
  $root->query( 'DELETE FROM permits WHERE instrumentID = 9002' );
  $root->query( "INSERT INTO referenceScan ( ID, instrumentID, personID, type, experimentIDs, referenceTime, nWavelength, nPoints, startWavelength, stopWavelength )
                 VALUES ( 9002, 9002, 103, 'RI', '2', '2026-01-01', 1, 1, 200, 300 )" );
  assert_eq( 553, hw_status( hw( 'delete_instrument', 104, array( 9002 ) ) ), 'an instrument with a reference scan' );
  assert_eq( 'referenceScan:1', q1( $app, "SELECT us3_hardware_dependents( 'instrument', 9002 )" ) );
  assert_eq( 2, $count( 'instrument' ), 'no instrument was deleted' );
  assert_eq( array(), hw_audit( "action LIKE '%DELETE'" ), 'refusals are not audited' );

  // Several kinds are all named, and the refusal text carries the list
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 9002 )' );
  hw_exp( 9704, array( 'instrumentID' => 9002 ) );
  assert_eq( 'experiment:1,permit:1,referenceScan:1', q1( $app, "SELECT us3_hardware_dependents( 'instrument', 9002 )" ) );
  $db = connect( 'app' );
  multi( $db, "CALL delete_instrument( '" . acct_guid( 104 ) . "', '" . acct_pw( 104 ) . "', 9002 )" );
  assert_eq( 'The instrument is in use (experiment:1,permit:1,referenceScan:1)', q1( $db, 'SELECT @US3_LAST_ERROR' ) );

  // Unused hardware still deletes, as in 4.2, and a rotor takes its calibrations with it
  $root->query( 'DELETE FROM experiment WHERE experimentID >= 9000' );
  $root->query( 'DELETE FROM permits WHERE instrumentID = 9002' );
  $root->query( 'DELETE FROM referenceScan WHERE ID = 9002' );
  assert_eq( 0, hw_status( hw( 'delete_instrument', 104, array( 9002 ) ) ), 'an unused instrument is deleted' );
  assert_eq( 1, $count( 'instrument' ) );
  assert_eq( 0, hw_status( hw( 'delete_rotor_calibration', 104, array( 9002 ) ) ), 'an unused calibration is deleted' );
  assert_eq( 1, $count( 'rotorCalibration' ) );
  assert_eq( 0, hw_status( hw( 'delete_rotor', 104, array( 9001 ) ) ), 'an unused rotor is deleted' );
  assert_eq( 0, $count( 'rotorCalibration' ), 'with its calibrations' );
  assert_eq( 1, $count( 'rotor' ) );
  $root->close();
}

function test_the_operator_must_hold_the_permit_and_the_caller_need_not()
{
  hw_fixture();
  // Operator 103 holds the permit on instrument 9001 in lab 9001; 102 has none; 9002 is in lab 9001 as well
  assert_eq( 0, hw_fn( 'verify_operator_permission', 104, array( 9001, 9001, 103 ) ), 'a data manager records an experiment for the permitted operator' );
  assert_eq( 0, hw_fn( 'verify_operator_permission', 103, array( 9001, 9001, 103 ) ), 'the operator for themselves' );
  assert_eq( 202, hw_fn( 'verify_operator_permission', 104, array( 9001, 9001, 104 ) ), 'the operator must hold the permit, not the caller' );
  assert_eq( 202, hw_fn( 'verify_operator_permission', 104, array( 9001, 9002, 103 ) ), 'a permit on one instrument is not a permit on another' );
  assert_eq( 203, hw_fn( 'verify_operator_permission', 104, array( 9002, 9001, 103 ) ), 'the instrument must sit in the lab' );
  assert_eq( 201, hw_fn( 'verify_operator_permission', 102, array( 9001, 9001, 103 ) ), 'an unverified caller' );
  // Creating a record for another owner: the owner, a level 3 or above, or a holder of any instrument permit
  assert_eq( 0, hw_fn( 'verify_owner_permission', 103, array( 104, null ) ), 'a permit on any instrument lets the caller save for an investigator' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM permits WHERE personID = 103' );
  assert_eq( 201, hw_fn( 'verify_owner_permission', 103, array( 104, null ) ), 'without a permit an analyst cannot' );
  assert_eq( 0, hw_fn( 'verify_owner_permission', 103, array( 103, null ) ), 'the owner can' );
  assert_eq( 0, hw_fn( 'verify_owner_permission', 104, array( 103, null ) ), 'a data manager can' );
  $root->close();
}

function test_a_permit_for_a_missing_instrument_is_refused()
{
  acct_fixture();
  permit_fixture();   // instruments 11 to 14 exist; account 103 holds permits on 11 and 12
  $rt  = runtime_db();
  $bad = 404;   // CONSTRAINT_FAILED
  $before = permit_rows( 103 );
  assert_eq( $bad, acct_update( $rt, 101, 103, array( 'phone' => '777' ), '11:12:99999' ), 'a permit naming no instrument' );
  assert_eq( $before, permit_rows( 103 ), 'no permit changed' );
  assert_eq( '555', acct_row( 103 )['phone'], 'and the account was not saved' );
  assert_eq( array(), array_filter( audit_rows( 103 ), function ( $r ) { return strpos( $r['new_values'], 'instrumentPermissions' ) !== false; } ), 'no audit row' );
  assert_eq( 0, acct_update( $rt, 101, 103, array(), '11:13' ), 'existing instruments are accepted' );

  // A permit already held on an instrument that has since gone is left alone while the list stays as it is
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 98765 )' );
  $root->close();
  assert_eq( 0, acct_update( $rt, 101, 103, array( 'phone' => '888' ), '11:13:98765' ), 'an orphan permit already held is not newly granted' );
  assert_eq( '888', acct_row( 103 )['phone'] );
  assert_eq( $bad, acct_update( $rt, 101, 103, array(), '11:13:98765:98766' ), 'but a new orphan is refused' );
}

function hw_audit_by( $action )
{
  return hw_audit( "action = '$action'" );
}

function test_every_hardware_write_is_audited_with_the_verified_actor()
{
  hw_fixture();
  $expect = array(
    'add_rotor' => 'ROTOR_CREATE', 'add_rotor_calibration' => 'CALIBRATION_CREATE', 'replace_rotor_calibration' => null,
    'delete_rotor_calibration' => 'CALIBRATION_DELETE', 'delete_rotor' => 'ROTOR_DELETE', 'add_instrument' => 'INSTRUMENT_CREATE',
    'add_instrument_new' => 'INSTRUMENT_CREATE', 'update_instrument' => 'INSTRUMENT_UPDATE', 'update_instrument_new' => 'INSTRUMENT_UPDATE',
    'update_instrument_set_selected' => 'INSTRUMENT_SELECT', 'update_instrument_set_unselected' => 'INSTRUMENT_SELECT',
    'update_instrument_select_by_id' => 'INSTRUMENT_SELECT', 'delete_instrument' => 'INSTRUMENT_DELETE', 'add_radialcal' => 'RADIALCAL_CREATE',
    'decode_instrument_passw' => 'INSTRUMENT_SECRET_READ', 'get_instrument_selected' => null, 'get_info_for_referenceScan' => null,
    'new_referenceScanRecord' => 'REFERENCE_SCAN_CREATE', 'upload_referenceScanData' => 'REFERENCE_SCAN_UPLOAD',
    'clear_referenceScanRecord' => 'REFERENCE_SCAN_CLEAR',
  );
  $n = 0;
  foreach ( hw_writers() as $name => $make )
  {
    list( $proc, $args ) = $make( ++$n );
    $before = count( hw_audit() );
    $sets   = hw( $proc, 104, $args );
    assert_eq( false, hw_refused( $sets ), $name );
    $rows = array_slice( hw_audit(), $before );
    if ( $expect[ $name ] === null )
    {
      assert_eq( array(), $rows, "$name writes no audit row" );
      continue;
    }
    assert_eq( 1, count( $rows ), "$name writes exactly one audit row" );
    assert_eq( $expect[ $name ], $rows[0]['action'], $name );
    assert_eq( 104, (int) $rows[0]['actor_personID'], "$name records the verified caller" );
  }

  // Values: the old and new state, and a created ID that matches the row
  $rows = hw_audit_by( 'INSTRUMENT_UPDATE' );
  $upd  = json_decode( $rows[1]['old_values'], true );
  assert_eq( 'inst 2', $upd['name'], 'the old name' );
  assert_eq( 'inst 2b', json_decode( $rows[1]['new_values'], true )['name'], 'the new name' );
  assert_eq( '9002', $rows[0]['target_id'], 'the target is the instrument' );
  $created = hw_audit_by( 'ROTOR_CREATE' )[0];
  assert_eq( q1( connect( 'app' ), "SELECT rotorID FROM rotor WHERE name = 'new rotor 1'" ), $created['target_id'], 'the created rotor ID' );
  assert_eq( 'rotor', $created['target_type'] );
  assert_eq( 'instrument', hw_audit_by( 'INSTRUMENT_DELETE' )[0]['target_type'] );
  assert_eq( 'inst 2b', json_decode( hw_audit_by( 'INSTRUMENT_DELETE' )[0]['old_values'], true )['name'], 'the deleted instrument is recorded' );

  // No secret reaches the audit trail
  foreach ( hw_audit() as $r )
    foreach ( array( 'old_values', 'new_values' ) as $c )
    {
      assert_true( strpos( (string) $r[ $c ], 'secret-pw' ) === false && strpos( (string) $r[ $c ], 's3cret' ) === false
                   && strpos( (string) $r[ $c ], '"pw"' ) === false, 'no password in the audit trail' );
    }
  $new = json_decode( hw_audit_by( 'INSTRUMENT_CREATE' )[1]['new_values'], true );
  assert_eq( true, $new['optimaDBpasswordSet'], 'only that a password is set' );

  // Numeric values are JSON numbers
  $numeric = array( 'labID', 'optimaPort', 'optimaPortMsg', 'RadCalWvl', 'optimaDBpasswordChanged', 'selected', 'radialCalID',
                    'calibrationID', 'rotorID', 'experimentID', 'abstractRotorID', 'speed', 'rotorCalID', 'experiments' );
  $seen = 0;
  foreach ( hw_audit() as $r )
    foreach ( array( 'old_values', 'new_values' ) as $c )
      foreach ( (array) json_decode( (string) $r[ $c ], true ) as $k => $v )
        if ( in_array( $k, $numeric, true ) && $v !== null )
        {
          $seen++;
          assert_true( is_int( $v ), "{$r['action']} $c $k is a JSON number: " . var_export( $v, true ) );
        }
  assert_true( $seen > 0, 'numeric audit values were checked' );

  // The row-count and last-insert contracts of the desktop procedures are unchanged by the audit insert
  $db = connect( 'app' );
  multi( $db, "CALL add_instrument( '" . acct_guid( 104 ) . "', '" . acct_pw( 104 ) . "', 'x', 'y', 9001 )" );
  assert_eq( q1( $db, "SELECT instrumentID FROM instrument WHERE name = 'x'" ), q1( $db, 'SELECT @LAST_INSERT_ID' ), 'the new ID is still reported' );

  // A refused delete (dependent present) and a change by a caller without authority leave no audit row
  $before = count( hw_audit() );
  hw( 'delete_instrument', 104, array( 9001 ) );
  hw( 'update_instrument_new', 103, array( 9002, 'zz', 'S2', 9001, 'h', 1, 'd', 'u', 'p', 'UV/visible', 'UV/visible', '(not installed)', 1, 'a', 1 ) );
  assert_eq( $before, count( hw_audit() ), 'refusals are not audited' );
}

function test_reading_the_instrument_secret_is_audited()
{
  hw_fixture();
  $sets = hw( 'decode_instrument_passw', 104, array( 9001 ) );
  assert_eq( 's3cret', reset( $sets[0][0] ), 'a data manager still reads the secret' );
  $a = hw_audit_by( 'INSTRUMENT_SECRET_READ' );
  assert_eq( 1, count( $a ), 'one audit row' );
  assert_eq( 104, (int) $a[0]['actor_personID'] );
  assert_eq( '9001', $a[0]['target_id'] );
  assert_eq( null, $a[0]['old_values'], 'the audit row carries no value' );
  assert_eq( null, $a[0]['new_values'] );
  hw( 'decode_instrument_passw', 103, array( 9001 ) );
  assert_eq( 1, count( hw_audit_by( 'INSTRUMENT_SECRET_READ' ) ), 'a refused read is not recorded as a read' );
}

function test_the_credential_column_is_still_returned_to_an_analyst()
{
  // Known limit: get_instrument_info_new hands the connection secret to every level 2 caller, as in 4.2.
  // The catalog's hardware.restricted_info cell says "No grant" for analysts; this locks the 4.2 behavior
  // until a desktop trace decides otherwise.
  hw_fixture();
  $sets = hw( 'get_instrument_info_new', 103, array( 9001 ) );
  assert_eq( 0, hw_status( $sets ) );
  $row = $sets[1][0];
  assert_eq( 's3cret', array_values( array_filter( $row, function ( $k ) { return strpos( $k, 'DECODE' ) === 0; }, ARRAY_FILTER_USE_KEY ) )[0], 'the credential is returned' );
  assert_eq( array(), hw_audit(), 'and no audit row is written for it' );
}

function test_a_null_password_keeps_the_stored_instrument_password()
{
  hw_fixture();
  $secret = function () { return q1( connect( 'app' ), "SELECT DECODE( optimaDBpassw, 'secretOptimaDB' ) FROM instrument WHERE instrumentID = 9001" ); };
  $args = function ( $pw ) { return array( 9001, 'inst 1', 'S1', 9001, 'optima.example.org', 5432, 'AUC_DATA_DB', 'optuser', $pw,
                                           'UV/visible', 'Rayleigh Interference', '(not installed)', 250, '', 8827 ); };
  assert_eq( 0, hw_status( hw( 'update_instrument_new', 104, $args( null ) ) ) );
  assert_eq( 's3cret', $secret(), 'NULL keeps the stored password' );
  assert_eq( 0, json_decode( hw_audit_by( 'INSTRUMENT_UPDATE' )[0]['new_values'], true )['optimaDBpasswordChanged'], 'recorded as unchanged' );
  assert_eq( 'AUC_DATA_DB', q1( connect( 'app' ), 'SELECT optimaDBname FROM instrument WHERE instrumentID = 9001' ), 'the other columns are written' );

  assert_eq( 0, hw_status( hw( 'update_instrument_new', 104, $args( 'n3w-pw' ) ) ) );
  assert_eq( 'n3w-pw', $secret(), 'a value replaces it' );
  assert_eq( 1, json_decode( hw_audit_by( 'INSTRUMENT_UPDATE' )[1]['new_values'], true )['optimaDBpasswordChanged'], 'recorded as changed' );

  assert_eq( 0, hw_status( hw( 'update_instrument_new', 104, $args( 'n3w-pw' ) ) ) );
  assert_eq( 0, json_decode( hw_audit_by( 'INSTRUMENT_UPDATE' )[2]['new_values'], true )['optimaDBpasswordChanged'], 'the same value is no change' );

  assert_eq( 0, hw_status( hw( 'update_instrument_new', 104, $args( '' ) ) ) );
  assert_eq( '', $secret(), 'an empty string is still stored, as the desktop sends it' );
  foreach ( hw_audit() as $r )
    assert_true( strpos( (string) $r['new_values'], 'n3w-pw' ) === false && strpos( (string) $r['old_values'], 'n3w-pw' ) === false, 'no password in the audit trail' );
}

function test_an_instrument_with_optima_operations_is_not_deleted()
{
  hw_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "DELETE FROM optimaOperation WHERE instrumentID >= 9000" );
  $root->query( "INSERT INTO optimaOperation ( operationID, kind, instrumentID, actorID, state, outcome, createdAt, updatedAt )
                 VALUES ( '" . uuid() . "', 'submit', 9002, 104, 'REFUSED', 'NOT_PERMITTED', UTC_TIMESTAMP(), UTC_TIMESTAMP() )" );
  assert_eq( 553, hw_status( hw( 'delete_instrument', 104, array( 9002 ) ) ), 'an instrument the Optima plugin has operated' );
  assert_eq( 'optimaOperation:1', q1( connect( 'app' ), "SELECT us3_hardware_dependents( 'instrument', 9002 )" ) );
  assert_eq( 1, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM instrument WHERE instrumentID = 9002' ), 'it is kept' );
  $root->query( "DELETE FROM optimaOperation WHERE instrumentID >= 9000" );
  assert_eq( 0, hw_status( hw( 'delete_instrument', 104, array( 9002 ) ) ), 'without the operation it is deleted' );
  $root->close();
}
