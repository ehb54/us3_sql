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

function test_admin_name_edits_advance_the_version_without_changing_login_fields()
{
  $db = connect();
  $db->set_charset( 'utf8mb4' );
  $db->begin_transaction();
  try
  {
    $db->query( "UPDATE people SET authenticatePAM = 1, activated = 0, lastLogin = NULL WHERE personID = 3" );
    $login = "SELECT password, activated, lastLogin FROM people WHERE personID = 3";
    $original = q( $db, $login );
    foreach ( array( 'Ada', 'ADA', 'ÁDA', null, 'Ada' ) as $name )
    {
      $before = rv_row( $db, 'people', 'personID = 3' );
      $args = array( 3, $name, 'Test', '', '', '', '', '', 'analyst2@example.org', '', 'unused' );
      $r = call_proc( $db, 'update_person', 'admin', $args );
      assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'admin edit' );
      assert_true( $name === q1( $db, 'SELECT fname FROM people WHERE personID = 3' ), 'stored name' );
      assert_true( rv_row( $db, 'people', 'personID = 3' )['rowVersion'] > $before['rowVersion'],
                   'name edit advances version: ' . var_export( $name, true ) );
      assert_eq( $original, q( $db, $login ), 'other person keeps login fields' );
    }
  }
  finally
  {
    $db->rollback();
  }
}

// An administrator's edit of another ordinary account keeps its password and login state, whatever
// new password the caller sends. The desktop may send an empty one, which must not be stored.
function test_admin_edit_with_an_empty_password_keeps_the_other_persons_password()
{
  $db = connect();
  $db->begin_transaction();
  try
  {
    $db->query( "UPDATE people SET authenticatePAM = 0, activated = 0, lastLogin = NULL WHERE personID = 3" );
    $login = "SELECT password, activated, lastLogin FROM people WHERE personID = 3";
    $original = q( $db, $login );
    foreach ( array( '', 'administrator-own-password' ) as $sent )
    {
      $name = $sent === '' ? 'Empty' : 'Sent';
      $args = array( 3, $name, 'Test', '', '', '', '', '', 'analyst2@example.org', '', $sent );
      $r = call_proc( $db, 'update_person', 'admin', $args );
      assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'admin edit' );
      assert_eq( $name, q1( $db, 'SELECT fname FROM people WHERE personID = 3' ), 'stored name' );
      assert_eq( $original, q( $db, $login ), 'other person keeps login fields' );
    }
  }
  finally
  {
    $db->rollback();
  }
}

// MariaDB 10.5 and later check a missing value after BEFORE INSERT triggers, so in strict mode a
// NOT NULL enum with no default no longer takes its first value. Every such enum has that default.
function test_enums_on_versioned_tables_keep_their_first_value_default()
{
  $db = connect();
  $missing = q( $db, "SELECT CONCAT( c.TABLE_NAME, '.', c.COLUMN_NAME ) AS col FROM information_schema.COLUMNS c
                       JOIN information_schema.TRIGGERS t ON t.TRIGGER_SCHEMA = c.TABLE_SCHEMA AND t.EVENT_OBJECT_TABLE = c.TABLE_NAME
                        AND t.EVENT_MANIPULATION = 'INSERT' AND t.ACTION_TIMING = 'BEFORE'
                       WHERE c.TABLE_SCHEMA = DATABASE() AND c.DATA_TYPE = 'enum' AND c.IS_NULLABLE = 'NO'
                        AND c.COLUMN_DEFAULT IS NULL" );
  assert_eq( array(), $missing, 'enums without a default' );

  $db->query( "SET SESSION sql_mode = 'STRICT_TRANS_TABLES'" );
  $db->query( "INSERT INTO autoflowGMPReportEsign ( autoflowID ) VALUES ( 535353 )" );
  assert_eq( 'NO', q1( $db, "SELECT eSignStatusAll FROM autoflowGMPReportEsign WHERE ID = {$db->insert_id}" ), 'first value' );
}

function test_repeated_status_polls_preserve_the_last_change_time()
{
  $db = connect( 'app' );
  list( $run, $analysis ) = new_run( $db );
  $db->query( "INSERT INTO HPCAnalysisRequest (HPCAnalysisRequestGUID, investigatorGUID, submitterGUID) VALUES (UUID(), UUID(), UUID())" );
  $db->query( "INSERT INTO HPCAnalysisResult (HPCAnalysisRequestID) VALUES ({$db->insert_id})" );
  $result = $db->insert_id;
  foreach ( array( array( 'autoflowAnalysis', "requestID = $analysis", 'status' ),
                   array( 'HPCAnalysisResult', "HPCAnalysisResultID = $result", 'queueStatus' ) ) as $case )
  {
    list( $table, $where, $col ) = $case;
    $db->query( "UPDATE $table SET $col = 'running', updateTime = '2020-01-01 12:00:00' WHERE $where" );
    $select = "SELECT updateTime, rowVersion FROM $table WHERE $where";
    $before = q( $db, $select )[0];
    $db->query( "UPDATE $table SET $col = 'running' WHERE $where" );
    assert_eq( $before, q( $db, $select )[0], "$table repeated poll" );
    $db->query( "UPDATE $table SET $col = 'completed' WHERE $where" );
    $after = q( $db, $select )[0];
    assert_true( $after['updateTime'] > $before['updateTime'] && $after['rowVersion'] > $before['rowVersion'], "$table changed status" );
  }
}
