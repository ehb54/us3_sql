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
