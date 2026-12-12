<?php
// Read procedures that check the caller. Each compares against the procedure that already checks the same rows.

function ra_call( $db, $proc, $who, $args = array(), $password = null )
{
  list( $guid, $pw ) = person( $who );
  $all = array_merge( array( $guid, $password === null ? $pw : $password ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
  return multi( $db, $sql );
}

// An edit with a label for an experiment. Returns the editedDataID.
function ra_edit( $exp, $label, $filename )
{
  $app = connect( 'app' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $app->query( "INSERT INTO rawData ( rawDataGUID, label, filename, experimentID, solutionID, channelID )
                VALUES ( UUID(), 'ra', 'ra.auc', $exp, 1, 1 )" );
  $raw = $app->insert_id;
  $app->query( "INSERT INTO editedData ( rawDataID, editGUID, label, filename ) VALUES ( $raw, UUID(), '$label', '$filename' )" );
  return $app->insert_id;
}

function ra_callers()
{
  return array( array( 'analyst', null ), array( 'analyst2', null ), array( 'admin', null ), array( 'analyst', 'wrong-pw' ) );
}

function test_get_edited_data_filenames_ids_matches_edit_permission()
{
  $db    = connect();
  $label = 'ra-run-' . uniqid();
  list( , $mine )   = new_experiment_call( $db, 'analyst', $label, 2 );
  list( , $theirs ) = new_experiment_call( $db, 'analyst2', $label, 3 );
  $a = ra_edit( $mine, $label, 'a.xml' );
  $b = ra_edit( $theirs, $label, 'b.xml' );

  foreach ( ra_callers() as $c )
  {
    list( $who, $pw ) = $c;
    $expect = array();
    foreach ( array( $a, $b ) as $id )
      if ( (int) ra_call( $db, 'get_editedData', $who, array( $id ), $pw )[0][0]['status'] === config_code( 'OK' ) )
        $expect[] = $id;

    $r  = ra_call( $db, 'get_editedDataFilenamesIDs', $who, array( $label ), $pw );
    $id = "$who/" . ( $pw === null ? 'ok' : 'badpw' );
    if ( $expect )
    {
      assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], "$id status" );
      $got = array_map( function ( $row ) { return (int) $row['editedDataID']; }, $r[1] );
      sort( $got );
      assert_eq( $expect, $got, "$id rows" );
    }
    else
    {
      assert_eq( config_code( 'NOTPERMITTED' ), (int) $r[0][0]['status'], "$id refused" );
      assert_eq( 1, count( $r ), "$id no rows" );
    }
  }

  $r = ra_call( $db, 'get_editedDataFilenamesIDs', 'analyst', array( 'ra-no-such-label' ) );
  assert_eq( 301, (int) $r[0][0]['status'], 'missing label' );
}
// A model owned by a person with a noise file. Returns the modelID.
function ra_model( $owner, $edit )
{
  $app = connect( 'app' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $app->query( "INSERT INTO model ( editedDataID, modelGUID, description, xml ) VALUES ( $edit, UUID(), 'ra', '<m/>' )" );
  $model = $app->insert_id;
  $app->query( "INSERT INTO modelPerson ( modelID, personID ) VALUES ( $model, $owner )" );
  $app->query( "INSERT INTO noise ( noiseGUID, editedDataID, modelID, noiseType, xml ) VALUES ( UUID(), $edit, $model, 'ti_noise', '<n/>' )" );
  return $model;
}

function test_get_noise_types_ids_matches_model_permission()
{
  $db   = connect();
  list( , $exp ) = new_experiment_call( $db, 'analyst', 'ra-noise-' . uniqid(), 2 );
  $edit  = ra_edit( $exp, 'ra-noise', 'n.xml' );
  $model = ra_model( 2, $edit );

  foreach ( array_merge( ra_callers(), array( array( 'analyst2', 'wrong-pw' ) ) ) as $c )
  {
    list( $who, $pw ) = $c;
    $id     = "$who/" . ( $pw === null ? 'ok' : 'badpw' );
    $oracle = (int) ra_call( $db, 'get_model_info', $who, array( $model ), $pw )[0][0]['status'];
    $r      = ra_call( $db, 'get_noiseTypesIDs', $who, array( $model ), $pw );
    assert_eq( $oracle, (int) $r[0][0]['status'], "$id status" );
    assert_eq( $oracle === config_code( 'OK' ) ? 1 : 0, isset( $r[1] ) ? count( $r[1] ) : 0, "$id rows" );
  }

  $oracle = (int) ra_call( $db, 'get_model_info', 'analyst', array( 987654 ) )[0][0]['status'];
  assert_eq( $oracle, (int) ra_call( $db, 'get_noiseTypesIDs', 'analyst', array( 987654 ) )[0][0]['status'], 'missing model' );
}

function test_get_aprofile_reads_require_a_signed_in_user()
{
  $db   = connect();
  $guid = '77777777-2222-4333-8444-' . substr( md5( uniqid() ), 0, 12 );
  $db->query( "INSERT INTO analysisprofile ( aprofileGUID, name, xml ) VALUES ( '$guid', 'ra-profile', '<p/>' )" );
  $id = $db->insert_id;

  // The sibling that checks only verify_user, refused by a bad password and by an unknown person
  $unknown = '00000000-0000-4000-8000-0000000000ff';
  list( $aguid, $apw ) = person( 'analyst' );
  $sib_bad = (int) ra_call( $db, 'get_buffer_component_info', 'analyst', array( 1 ), 'wrong-pw' )[0][0]['status'];
  $sib_unk = (int) multi( $db, "CALL get_buffer_component_info('$unknown', 'x', 1)" )[0][0]['status'];
  assert_true( $sib_bad !== config_code( 'OK' ), 'sibling refuses a bad password' );

  $calls = array( 'get_aprofile_desc' => array(), 'get_aprofile_info' => array( $guid ), 'get_aprofile_info_byID' => array( $id ) );
  foreach ( $calls as $proc => $args )
  {
    foreach ( array( 'analyst', 'analyst2', 'admin' ) as $who )
    {
      $r = ra_call( $db, $proc, $who, $args );
      assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], "$proc $who status" );
      assert_true( count( $r[1] ) >= 1, "$proc $who rows" );
    }

    $r = ra_call( $db, $proc, 'analyst', $args, 'wrong-pw' );
    assert_eq( $sib_bad, (int) $r[0][0]['status'], "$proc wrong password" );
    assert_eq( 1, count( $r ), "$proc wrong password no rows" );

    $r = multi( $db, "CALL $proc('$unknown', 'x'" . ( $args ? ', ' . sql_literal( $db, $args[0] ) : '' ) . ')' );
    assert_eq( $sib_unk, (int) $r[0][0]['status'], "$proc unknown user" );
    assert_eq( 1, count( $r ), "$proc unknown user no rows" );
  }
}
