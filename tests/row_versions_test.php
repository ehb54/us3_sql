<?php
// Row-version columns, the sequence and the triggers.

function rv_row( $db, $table, $where )
{
  return q( $db, "SELECT rowVersion, rowUpdatedAt, rowUpdatedBy, rowUpdatedVia FROM $table WHERE $where" )[0];
}

function test_existing_rows_read_version_zero()
{
  $db  = connect();
  $row = rv_row( $db, 'abstractRotor', 'abstractRotorID = 1' );
  assert_eq( 0, $row['rowVersion'], 'seeded row version' );
  assert_eq( null, $row['rowUpdatedAt'], 'seeded row time' );
  assert_eq( null, $row['rowUpdatedBy'], 'seeded row person' );
}

function test_insert_and_update_take_higher_unique_versions()
{
  $db = connect();
  $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'rv-a' )" );
  $id = $db->insert_id;
  $v1 = (int) rv_row( $db, 'lab', "labID = $id" )['rowVersion'];
  $db->query( "UPDATE lab SET name = 'rv-a' WHERE labID = $id" );
  $v2 = (int) rv_row( $db, 'lab', "labID = $id" )['rowVersion'];
  $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'rv-b' )" );
  $v3 = (int) rv_row( $db, 'lab', "labID = {$db->insert_id}" )['rowVersion'];
  assert_true( $v1 > 0 && $v2 > $v1 && $v3 > $v2, "versions increase: $v1, $v2, $v3" );
}

function test_delete_and_reinsert_same_key_gets_new_version()
{
  $db = connect();
  $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'rv-c' )" );
  $id = $db->insert_id;
  $v1 = (int) rv_row( $db, 'lab', "labID = $id" )['rowVersion'];
  $db->query( "DELETE FROM lab WHERE labID = $id" );
  $db->query( "INSERT INTO lab ( labID, labGUID, name ) VALUES ( $id, UUID(), 'rv-c' )" );
  $v2 = (int) rv_row( $db, 'lab', "labID = $id" )['rowVersion'];
  assert_true( $v2 > $v1, "reinserted row has a new version: $v1 then $v2" );
}

function test_attribution_follows_the_session_variables()
{
  $db = connect();
  $cases = array(
    // acting, US3_ID, client, expected person, expected via
    array( 'NULL', 'NULL', 'NULL', null, 'us3t_secure' ),
    array( '7',    '3',    "'desktop/us_edit 4.2.0'", 7, 'desktop/us_edit 4.2.0' ),
    array( 'NULL', '3',    'NULL', 3, 'us3t_secure' ),
    array( '0',    '3',    "'lims/slurm-worker'", null, 'lims/slurm-worker' ),
  );
  foreach ( $cases as $i => $c )
  {
    $db->query( "SET @US3_ACTING_ID = {$c[0]}, @US3_ID = {$c[1]}, @US3_CLIENT = {$c[2]}" );
    $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'rv-attr-$i' )" );
    $row = rv_row( $db, 'lab', "labID = {$db->insert_id}" );
    assert_eq( $c[3], $row['rowUpdatedBy'], "case $i person" );
    assert_eq( $c[4], $row['rowUpdatedVia'], "case $i client" );
    assert_true( $row['rowUpdatedAt'] !== null, "case $i time" );
  }
}

function test_people_last_login_alone_keeps_the_version()
{
  $db = connect();
  $id = person( 'analyst2' )[2];
  $db->query( "UPDATE people SET phone = LEFT( UUID(), 20 ) WHERE personID = $id" );
  $before = rv_row( $db, 'people', "personID = $id" );

  // An authenticated procedure call writes lastLogin through check_user
  $db->query( "SET @US3_COORDINATED = NULL" );
  call_proc( $db, 'get_person_info', 'analyst2', array( person( 'analyst2' )[2] ) );
  $db->query( "UPDATE people SET lastLogin = NOW() + INTERVAL 1 DAY WHERE personID = $id" );
  assert_eq( $before, rv_row( $db, 'people', "personID = $id" ), 'lastLogin-only changes' );

  $db->query( "UPDATE people SET lastLogin = NOW() - INTERVAL 1 DAY, phone = '555' WHERE personID = $id" );
  assert_true( rv_row( $db, 'people', "personID = $id" )['rowVersion'] > $before['rowVersion'],
               'a change beyond lastLogin takes a new version' );
}
