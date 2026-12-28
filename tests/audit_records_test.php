<?php
// The routines that write a GMP run's audit record, its history and its signature record.
// Each write must store what it was given, on the right row, with its time, and touch nothing else.
// A wrong login or a missing record must write nothing.

function audit_run()
{
  static $run = 610000;
  return ++$run;
}

// Every row of the audit tables, without the row-version columns.
function audit_snapshot()
{
  $app = connect( 'app' );
  $all = array();
  foreach ( array( 'autoflowStatus', 'autoflowHistory', 'autoflowFailed', 'autoflowGMPReport', 'autoflowGMPReportEsign',
                   'autoflowGMPReportEsignHistory', 'autoflowAnalysisHistory' ) as $table )
    foreach ( q( $app, "SELECT * FROM $table" ) as $row )
    {
      unset( $row['rowVersion'], $row['rowUpdatedAt'], $row['rowUpdatedBy'], $row['rowUpdatedVia'] );
      $all[ $table . '#' . ( isset( $row['ID'] ) ? $row['ID'] : $row['requestID'] ) ] = $row;
    }
  $app->close();
  return $all;
}

// The columns that differ, as "table#id.column". A new or deleted row is "table#id".
function audit_changes( $before, $after )
{
  $changes = array();
  foreach ( $before + $after as $key => $unused )
    if ( ! isset( $before[ $key ], $after[ $key ] ) )
      $changes[] = $key;
    else
      foreach ( $after[ $key ] as $column => $value )
        if ( $value !== $before[ $key ][ $column ] )
          $changes[] = "$key.$column";
  sort( $changes );
  return $changes;
}

function same( $expected, $actual, $msg )
{
  assert_true( $expected === $actual, "$msg: expected " . var_export( $expected, true ) . ', got ' . var_export( $actual, true ) );
}

// Calls a stored function as a person, or with a wrong password.
function call_func( $db, $name, $args, $password = null )
{
  list( $guid, $pw ) = person( 'analyst' );
  $all = array_merge( array( $guid, $password === null ? $pw : $password ), $args );
  return q1( $db, "SELECT $name( " . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ' )' );
}

function call_status( $db, $name, $args, $password = null, $who = 'analyst' )
{
  list( $guid, $pw ) = person( $who );
  $all = array_merge( array( $guid, $password === null ? $pw : $password ), $args );
  $sets = multi( $db, "CALL $name( " . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ' )' );
  return (int) $sets[0][0]['status'];
}

// A wrong login is refused and writes nothing.
function refuses_wrong_login( $db, $name, $args, $is_function = false )
{
  $before = audit_snapshot();
  if ( $is_function )
    same( null, call_func( $db, $name, $args, 'not-the-password' ), "$name with a wrong login" );
  else
    assert_true( call_status( $db, $name, $args, 'not-the-password' ) !== config_code( 'OK' ), "$name with a wrong login" );
  same( array(), audit_changes( $before, audit_snapshot() ), "$name with a wrong login writes nothing" );
}

function assert_recent( $time, $msg )
{
  assert_true( $time !== null && abs( strtotime( "$time UTC" ) - time() ) < 120, "$msg: " . var_export( $time, true ) );
}

// Connections in UTC, so that stored times compare with the clock.
function audit_connect()
{
  $db = connect();
  $db->query( "SET time_zone = '+00:00'" );
  return $db;
}

// Two status rows for two runs, whose IDs are not each other's run IDs.
function status_rows( $app )
{
  $rows = array();
  foreach ( array( 0, 1 ) as $i )
  {
    $run = audit_run();
    $app->query( "INSERT INTO autoflowStatus SET autoflowID = $run" );
    $rows[] = array( $app->insert_id, $run );
  }
  return $rows;
}

function test_new_status_records_store_the_event_and_its_time()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $app->query( "SET time_zone = '+00:00'" );
  foreach ( array( 'new_autoflowStatusGMPCreate_record'  => 'createdGMPrun',
                   'new_autoflowStatusStopOptima_record' => 'stopOptima',
                   'new_autoflowStatusSkipOptima_record' => 'skipOptima',
                   'new_autoflowStatusRI_record'         => 'importRI',
                   'new_autoflowStatusIP_record'         => 'importIP' ) as $name => $column )
  {
    $run  = audit_run();
    $json = "{\"$column\":\"entered by the operator\"}";
    refuses_wrong_login( $db, $name, array( $run, $json ), true );

    $before = audit_snapshot();
    $id = (int) call_func( $db, $name, array( $run, $json ) );
    assert_true( $id > 0, "$name returns the record's ID" );
    same( array( "autoflowStatus#$id" ), audit_changes( $before, audit_snapshot() ), "$name adds one record" );

    $row = q( $app, "SELECT * FROM autoflowStatus WHERE ID = $id" )[0];
    same( (string) $run, (string) $row['autoflowID'], "$name run" );
    same( $json, $row[ $column ], "$name content" );
    assert_recent( $row[ $column . 'ts' ], "$name time" );
  }
}

// These record events of a development run, with the times the caller gives.
function test_new_status_records_of_development_runs_keep_the_given_times()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $app->query( "SET time_zone = '+00:00'" );
  $ri = '{"RI":"absorbance"}';
  $ip = '{"IP":"interference"}';
  foreach ( array(
    'new_autoflowStatusRI_IP_dev_record' => array( 'importRI' => $ri, 'importRIts' => '2024-01-02 03:04:05',
                                                   'importIP' => $ip, 'importIPts' => '2024-02-03 04:05:06' ),
    'new_autoflowStatusRI_dev_record'    => array( 'importRI' => $ri, 'importRIts' => '2024-01-02 03:04:05' ),
    'new_autoflowStatusIP_dev_record'    => array( 'importIP' => $ip, 'importIPts' => '2024-02-03 04:05:06' ) ) as $name => $values )
  {
    $run  = audit_run();
    $args = array_merge( array( $run ), array_values( $values ) );
    refuses_wrong_login( $db, $name, $args, true );

    $before = audit_snapshot();
    $id = (int) call_func( $db, $name, $args );
    assert_true( $id > 0, "$name returns the record's ID" );
    same( array( "autoflowStatus#$id" ), audit_changes( $before, audit_snapshot() ), "$name adds one record" );
    $row = q( $app, "SELECT * FROM autoflowStatus WHERE ID = $id" )[0];
    same( (string) $run, (string) $row['autoflowID'], "$name run" );
    foreach ( array( 'importRI', 'importRIts', 'importIP', 'importIPts' ) as $column )
      same( isset( $values[ $column ] ) ? $values[ $column ] : null, $row[ $column ], "$name $column" );
  }
}

function test_status_updates_store_the_event_and_its_time_on_one_run()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $app->query( "SET time_zone = '+00:00'" );
  foreach ( array( 'update_autoflowStatusStopOptima_record'     => 'stopOptima',
                   'update_autoflowStatusSkipOptima_record'     => 'skipOptima',
                   'update_autoflowStatusRI_record'             => 'importRI',
                   'update_autoflowStatusIP_record'             => 'importIP',
                   'update_autoflowStatusEditRI_record'         => 'editRI',
                   'update_autoflowStatusEditIP_record'         => 'editIP',
                   'update_autoflowStatusAnalysisABDE_record'   => 'analysisABDE',
                   'update_autoflowStatusAnalysisVelMwl_record' => 'analysisVelMwl',
                   'update_autoflowStatusReport_record'         => 'GMPreport' ) as $name => $column )
  {
    list( list( $id, $run ), list( $id2, $run2 ) ) = status_rows( $app );
    $json = "{\"$column\":\"entered by the operator\"}";
    refuses_wrong_login( $db, $name, array( $id, $run, $json ) );

    $before = audit_snapshot();
    foreach ( array( array( $id, $run2 ), array( $id2, $run ), array( 999999, 999999 ) ) as $wrong )
      same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( $wrong[0], $wrong[1], $json ) ), "$name on a record of another run" );
    same( array(), audit_changes( $before, audit_snapshot() ), "$name on a record of another run writes nothing" );

    same( config_code( 'OK' ), call_status( $db, $name, array( $id, $run, $json ) ), "$name status" );
    same( array( "autoflowStatus#$id.$column", "autoflowStatus#$id.{$column}ts" ), audit_changes( $before, audit_snapshot() ), "$name changes" );
    $row = q( $app, "SELECT * FROM autoflowStatus WHERE ID = $id" )[0];
    same( $json, $row[ $column ], "$name content" );
    assert_recent( $row[ $column . 'ts' ], "$name time" );
  }
}

// Meniscus positions and cancelled jobs accumulate: a later entry must not replace an earlier one.
function test_analysis_events_are_added_after_the_earlier_ones()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  foreach ( array( 'update_autoflowStatusAnalysisFitmen_record' => 'analysis',
                   'update_autoflowStatusAnalysisCancel_record' => 'analysisCancel' ) as $name => $column )
  {
    list( list( $id, $run ), list( $id2, $run2 ) ) = status_rows( $app );
    refuses_wrong_login( $db, $name, array( $id, $run, '2 / A / 280', 'first' ) );
    $before = audit_snapshot();
    foreach ( array( array( $id, $run2 ), array( $id2, $run ), array( 999999, 999999 ) ) as $wrong )
      same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( $wrong[0], $wrong[1], '2 / A / 280', 'first' ) ), "$name on a record of another run" );
    same( array(), audit_changes( $before, audit_snapshot() ), "$name on a record of another run writes nothing" );

    // Another run already has entries
    $app->query( "UPDATE autoflowStatus SET $column = '{\"4 / A / 280\":\"other run\"}' WHERE ID = $id2" );
    $before = audit_snapshot();
    $entries = array( '2 / A / 280' => 'first, by Ada, Test', '2 / B / 280' => 'second, by Bo, Test', '3 / A / 280' => 'third, by Cy, Test' );
    foreach ( $entries as $triple => $action )
      same( config_code( 'OK' ), call_status( $db, $name, array( $id, $run, $triple, $action ) ), "$name status" );
    same( array( "autoflowStatus#$id.$column" ), audit_changes( $before, audit_snapshot() ), "$name changes" );

    $stored = json_decode( q1( $app, "SELECT $column FROM autoflowStatus WHERE ID = $id" ), true );
    same( 3, count( $stored ), "$name keeps every entry" );
    foreach ( array_keys( $entries ) as $i => $triple )
    {
      same( array( $triple ), array_keys( $stored[ $i ] ), "$name entry $i triple" );
      list( $action, $time ) = explode( '; ', $stored[ $i ][ $triple ] );
      same( $entries[ $triple ], $action, "$name entry $i action" );
      assert_recent( $time, "$name entry $i time" );
    }

    // The first entry alone is an object
    same( config_code( 'OK' ), call_status( $db, 'delete_autoflow_status_record', array( $run2, $id2 ) ), 'delete' );
    list( list( $id3, $run3 ) ) = status_rows( $app );
    call_status( $db, $name, array( $id3, $run3, '2 / A / 280', 'only' ) );
    same( array( '2 / A / 280' ), array_keys( json_decode( q1( $app, "SELECT $column FROM autoflowStatus WHERE ID = $id3" ), true ) ), "$name first entry" );
  }
}

// The second writer starts before the first event is committed. Its snapshot
// still sees NULL, but appending must preserve the event already on disk.
function check_concurrent_analysis( $name, $column, $legacy = false )
{
  $app = connect( 'app' );
  list( list( $id, $run ) ) = status_rows( $app );
  $first = audit_connect();
  $second = audit_connect();
  $second->query( 'SET TRANSACTION ISOLATION LEVEL REPEATABLE READ' );
  $second->query( 'START TRANSACTION WITH CONSISTENT SNAPSHOT' );
  try
  {
    foreach ( array( 'A' => $first, 'B' => $second ) as $cell => $writer )
    {
      $args = array( $id, $run );
      if ( $legacy )
        $args[] = json_encode( array( $cell => "action $cell" ) );
      $args[] = $cell;
      $args[] = "action $cell";
      same( config_code( 'OK' ), call_status( $writer, $name, $args ), "$name writes $cell" );
    }
    $second->commit();
  }
  finally
  {
    $second->rollback();
  }
  $events = json_decode( q1( $app, "SELECT $column FROM autoflowStatus WHERE ID = $id" ), true );
  same( 2, count( $events ), "$name preserves both committed events" );
  foreach ( array( 'A', 'B' ) as $i => $cell )
  {
    same( array( $cell ), array_keys( $events[$i] ), "$name entry $i" );
    same( "action $cell", explode( '; ', $events[$i][$cell] )[0], "$name action $i" );
  }
}

function test_concurrent_meniscus_events()
{
  check_concurrent_analysis( 'update_autoflowStatusAnalysisFitmen_record', 'analysis' );
}

function test_concurrent_cancellation_events()
{
  check_concurrent_analysis( 'update_autoflowStatusAnalysisCancel_record', 'analysisCancel' );
}

function test_concurrent_legacy_meniscus_events()
{
  check_concurrent_analysis( 'update_autoflowStatusAnalysisFitmen_record_old', 'analysis', true );
}

// The run has a replacement status record by the time this client writes.
// It must not report success or attach the event to the new record.
function test_concurrent_replacement_rejects_the_old_status_id()
{
  $app = connect( 'app' );
  $db = audit_connect();
  foreach ( array( 'update_autoflowStatusAnalysisFitmen_record' => array( 'A', 'fit' ),
                   'update_autoflowStatusAnalysisCancel_record' => array( 'A', 'cancel' ),
                   'update_autoflowStatusAnalysisFitmen_record_old' => array( '{"A":"fit"}', 'A', 'fit' ) ) as $name => $event )
  {
    list( list( $id, $run ) ) = status_rows( $app );
    $db->query( 'SET TRANSACTION ISOLATION LEVEL REPEATABLE READ' );
    $db->query( 'START TRANSACTION WITH CONSISTENT SNAPSHOT' );
    try
    {
      $app->query( "DELETE FROM autoflowStatus WHERE ID = $id" );
      $app->query( "INSERT INTO autoflowStatus SET autoflowID = $run" );
      $before = audit_snapshot();
      $code = call_status( $db, $name, array_merge( array( $id, $run ), $event ) );
      $db->commit();
      same( array(), audit_changes( $before, audit_snapshot() ), "$name leaves replacement untouched" );
      same( config_code( 'NO_AUTOFLOW_RECORD' ), $code, "$name refuses a stale ID" );
    }
    finally
    {
      $db->rollback();
    }
  }
}

function test_the_earlier_meniscus_procedure_adds_entries_too()
{
  $db   = audit_connect();
  $app  = connect( 'app' );
  $name = 'update_autoflowStatusAnalysisFitmen_record_old';
  list( list( $id, $run ), list( $id2, $run2 ) ) = status_rows( $app );
  refuses_wrong_login( $db, $name, array( $id, $run, '{"a":"1"}', 'b', '2' ) );
  $before = audit_snapshot();
  foreach ( array( array( $id, $run2 ), array( $id2, $run ), array( 999999, 999999 ) ) as $wrong )
    same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( $wrong[0], $wrong[1], '{"a":"1"}', 'b', '2' ) ), 'another run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'another run writes nothing' );

  $app->query( "UPDATE autoflowStatus SET analysis = '{\"z\":\"other run\"}' WHERE ID = $id2" );
  $before = audit_snapshot();
  same( config_code( 'OK' ), call_status( $db, $name, array( $id, $run, '{"a":"1"}', 'a', '1' ) ), 'first' );
  same( array( 'a' => '1' ), json_decode( q1( $app, "SELECT analysis FROM autoflowStatus WHERE ID = $id" ), true ), 'first entry' );
  same( config_code( 'OK' ), call_status( $db, $name, array( $id, $run, '{"b":"2"}', 'b', '2' ) ), 'second' );
  same( array( array( 'a' => '1' ), array( 'b' => '2' ) ), json_decode( q1( $app, "SELECT analysis FROM autoflowStatus WHERE ID = $id" ), true ), 'both entries' );
  same( array( "autoflowStatus#$id.analysis" ), audit_changes( $before, audit_snapshot() ), 'changes' );
}

function test_a_failed_stage_is_recorded_with_its_time()
{
  $db   = audit_connect();
  $app  = connect( 'app' );
  $app->query( "SET time_zone = '+00:00'" );
  $run  = audit_run();
  $args = array( $run, 'EDITING', '{"msg":"no data"}' );
  refuses_wrong_login( $db, 'new_autoflow_failed_record', $args, true );
  $before = audit_snapshot();
  $id = (int) call_func( $db, 'new_autoflow_failed_record', $args );
  assert_true( $id > 0, 'returns the ID' );
  same( array( "autoflowFailed#$id" ), audit_changes( $before, audit_snapshot() ), 'adds one record' );
  $row = q( $app, "SELECT * FROM autoflowFailed WHERE ID = $id" )[0];
  same( array( (string) $run, 'EDITING', '{"msg":"no data"}' ), array( (string) $row['autoflowID'], $row['failedStage'], $row['failedMsg'] ), 'content' );
  assert_recent( $row['failedTs'], 'time' );
}

function test_status_and_failure_records_are_deleted_only_for_their_own_run()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  foreach ( array( 'delete_autoflow_status_record' => 'autoflowStatus', 'delete_autoflow_failed_record' => 'autoflowFailed' ) as $name => $table )
  {
    $rows = array();
    foreach ( array( 0, 1 ) as $i )
    {
      $run = audit_run();
      $app->query( "INSERT INTO $table SET autoflowID = $run" );
      $rows[] = array( $app->insert_id, $run );
      $app->query( "INSERT INTO autoflow SET ID = $run, protName = 'audit', failedID = {$rows[$i][0]}" );
    }
    list( list( $id, $run ), list( $id2, $run2 ) ) = $rows;
    refuses_wrong_login( $db, $name, array( $run, $id ) );
    $before = audit_snapshot();
    foreach ( array( array( $run2, $id ), array( $run, $id2 ) ) as $wrong )
      same( config_code( 'OK' ), call_status( $db, $name, $wrong ), "$name on another run" );
    same( array(), audit_changes( $before, audit_snapshot() ), "$name on another run deletes nothing" );
    same( (string) $id, (string) q1( $app, "SELECT failedID FROM autoflow WHERE ID = $run" ), "$name on another run keeps the run's link" );

    same( config_code( 'OK' ), call_status( $db, $name, array( $run, $id ) ), "$name status" );
    same( array( "$table#$id" ), audit_changes( $before, audit_snapshot() ), "$name deletes one record" );
    same( (string) $id2, (string) q1( $app, "SELECT failedID FROM autoflow WHERE ID = $run2" ), 'the other run keeps its link' );
    if ( $table === 'autoflowFailed' )
      same( null, q1( $app, "SELECT failedID FROM autoflow WHERE ID = $run" ), 'the run no longer points at the failure' );
    $app->query( "DELETE FROM autoflow WHERE ID IN ( $run, $run2 )" );
  }
}

// A value for every column of a table, by type, so that a column left out of a copy shows.
function filled_row( $app, $table, $id, $skip = array() )
{
  $set = array();
  foreach ( q( $app, "SELECT COLUMN_NAME AS c, DATA_TYPE AS t, COLUMN_TYPE AS ct, CHARACTER_MAXIMUM_LENGTH AS len, ORDINAL_POSITION AS n
                      FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$table'
                      AND COLUMN_NAME NOT LIKE 'row%'" ) as $c )
  {
    if ( in_array( $c['c'], $skip ) )
      continue;
    if ( $c['c'] === 'ID' || $c['c'] === 'requestID' )
      $v = $id;
    elseif ( $c['t'] === 'enum' )
    {
      preg_match_all( "/'([^']*)'/", $c['ct'], $m );
      $v = "'" . end( $m[1] ) . "'";
    }
    elseif ( in_array( $c['t'], array( 'int', 'tinyint', 'smallint', 'bigint', 'float', 'double', 'decimal' ) ) )
      $v = $c['t'] === 'tinyint' ? 1 : 700 + $c['n'];
    elseif ( in_array( $c['t'], array( 'timestamp', 'datetime' ) ) )
      $v = "'2024-03-04 05:06:" . sprintf( '%02d', $c['n'] ) . "'";
    elseif ( $c['t'] === 'longtext' || $c['t'] === 'json' )
      $v = "'{\"{$c['c']}\":{$c['n']}}'";
    else
      $v = "'" . substr( $c['c'] . $c['n'], 0, $c['len'] ? min( 40, (int) $c['len'] ) : 40 ) . "'";
    $set[] = "`{$c['c']}` = $v";
  }
  $app->query( "INSERT INTO $table SET " . implode( ', ', $set ) );
}

function plain_row( $app, $table, $id )
{
  $rows = q( $app, "SELECT * FROM $table WHERE ID = $id" );
  if ( ! $rows )
    return null;
  unset( $rows[0]['rowVersion'], $rows[0]['rowUpdatedAt'], $rows[0]['rowUpdatedBy'], $rows[0]['rowUpdatedVia'] );
  return $rows[0];
}

function test_a_run_moves_to_history_with_every_column()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $run = audit_run();
  $other = audit_run();
  filled_row( $app, 'autoflow', $run );
  $app->query( "INSERT INTO autoflow SET ID = $other, protName = 'other'" );
  $live = plain_row( $app, 'autoflow', $run );
  foreach ( $live as $column => $value )
    assert_true( $value !== null, "the live run has a value in $column" );

  refuses_wrong_login( $db, 'new_autoflow_history_record', array( $run ) );
  $before = audit_snapshot();
  q1( $db, 'SELECT LAST_INSERT_ID(987654)' );
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, 'new_autoflow_history_record', array( 999999 ) ), 'missing run' );
  same( '0', (string)q1( $db, 'SELECT @LAST_INSERT_ID' ), 'missing run returns no ID' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'missing run copies nothing' );
  q1( $db, 'SELECT LAST_INSERT_ID(987654)' );
  same( config_code( 'OK' ), call_status( $db, 'new_autoflow_history_record', array( $run ) ), 'status' );
  same( (string)$run, (string)q1( $db, 'SELECT @LAST_INSERT_ID' ), 'history returns the copied run ID' );
  same( array( "autoflowHistory#$run" ), audit_changes( $before, audit_snapshot() ), 'copies one run' );
  same( $live, plain_row( $app, 'autoflowHistory', $run ), 'every column' );
  same( 'COMPLETED', q1( $app, "SELECT reporting FROM autoflowStages WHERE autoflowID = $run" ), 'reporting is completed' );
  same( null, q1( $app, "SELECT reporting FROM autoflowStages WHERE autoflowID = $other" ), 'the other run has no stages row' );

  // Links to the signature record go to the live run and its history, and to no other run
  same( config_code( 'OK' ), call_status( $db, 'new_autoflow_history_record', array( $other ) ), 'the other run' );
  $before = audit_snapshot();
  $link = function ( $table, $id ) use ( $app ) { return (string) q1( $app, "SELECT gmpReviewID FROM $table WHERE ID = $id" ); };
  $was  = $link( 'autoflow', $other );
  $list = multi( $db, "CALL update_autoflow_with_gmpReviewID( '" . person( 'analyst' )[0] . "', 'not-the-password', $run, 4321 )" );
  assert_true( (int) $list[0][0]['status'] !== config_code( 'OK' ), 'link with a wrong login' );
  assert_true( $link( 'autoflow', $run ) !== '4321', 'a wrong login changes no link' );
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, 'update_autoflow_with_gmpReviewID', array( 999999, 4321 ) ), 'link of a missing run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'no link changed' );
  same( config_code( 'OK' ), call_status( $db, 'update_autoflow_with_gmpReviewID', array( $run, 4321 ) ), 'link' );
  same( array( "autoflowHistory#$run.gmpReviewID" ), audit_changes( $before, audit_snapshot() ), 'one history link' );
  same( array( '4321', '4321', $was ), array( $link( 'autoflow', $run ), $link( 'autoflowHistory', $run ), $link( 'autoflow', $other ) ), 'links' );

  // A run only in history, and a run only live
  $app->query( "DELETE FROM autoflow WHERE ID = $run" );
  $app->query( "DELETE FROM autoflowHistory WHERE ID = $other" );
  same( config_code( 'OK' ), call_status( $db, 'update_autoflow_with_gmpReviewID', array( $run, 55 ) ), 'history only' );
  same( config_code( 'OK' ), call_status( $db, 'update_autoflow_with_gmpReviewID', array( $other, 66 ) ), 'live only' );
  same( array( '55', '66' ), array( $link( 'autoflowHistory', $run ), $link( 'autoflow', $other ) ), 'links' );
  $app->query( "DELETE FROM autoflow WHERE ID = $other" );
}

function test_history_changes_reach_one_run()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $run   = audit_run();
  $other = audit_run();
  foreach ( array( $run, $other ) as $id )
    $app->query( "INSERT INTO autoflowHistory SET ID = $id, protName = 'audit', devRecord = 'YES'" );

  $name = 'mark_autoflowHistoryDevRun_Processed';
  refuses_wrong_login( $db, $name, array( $run ) );
  $before = audit_snapshot();
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( 999999 ) ), 'mark a missing run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'a missing run changes nothing' );
  same( config_code( 'OK' ), call_status( $db, $name, array( $run ) ), 'mark' );
  same( array( "autoflowHistory#$run.devRecord" ), audit_changes( $before, audit_snapshot() ), 'marks one run' );
  same( 'Processed', q1( $app, "SELECT devRecord FROM autoflowHistory WHERE ID = $run" ), 'marked' );

  $name = 'delete_autoflow_history_record';
  refuses_wrong_login( $db, $name, array( $run ) );
  $before = audit_snapshot();
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( 999999 ) ), 'delete a missing run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'a missing run deletes nothing' );
  same( config_code( 'OK' ), call_status( $db, $name, array( $run ) ), 'delete' );
  same( array( "autoflowHistory#$run" ), audit_changes( $before, audit_snapshot() ), 'deletes one run' );

  $name = 'delete_autoflow_analysis_history_records_by_autoflowID';
  foreach ( array( 1 => $run, 2 => $run, 3 => $other ) as $n => $id )
    $app->query( "INSERT INTO autoflowAnalysisHistory SET requestID = " . ( $run * 10 + $n ) . ", tripleName = 't', filename = 'f',
                  aprofileGUID = UUID(), invID = 1, autoflowID = $id" );
  refuses_wrong_login( $db, $name, array( $run ) );
  $before = audit_snapshot();
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( 999999 ) ), 'delete analyses of a missing run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'a missing run deletes no analyses' );
  same( config_code( 'OK' ), call_status( $db, $name, array( $run ) ), 'delete analyses' );
  same( array( 'autoflowAnalysisHistory#' . ( $run * 10 + 1 ), 'autoflowAnalysisHistory#' . ( $run * 10 + 2 ) ),
        audit_changes( $before, audit_snapshot() ), "deletes the run's analyses" );
}

function test_the_signature_record_keeps_what_was_written()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $lists = array( 'operatorListJson', 'reviewersListJson', 'approversListJson', 'smeListJson' );
  $json  = function ( $what, $columns ) { return array_map( function ( $c ) use ( $what ) { return "{\"$c\":\"$what\"}"; }, $columns ); };
  $columns = implode( ', ', $lists );
  $ids = array();
  foreach ( array( 0, 1 ) as $i )
  {
    $run  = audit_run();
    $args = array_merge( array( $run, "run $run" ), $json( 'new', $lists ), array( '{"log":"new"}' ) );
    refuses_wrong_login( $db, 'new_gmp_review_record', $args );
    $before = audit_snapshot();
    same( config_code( 'OK' ), call_status( $db, 'new_gmp_review_record', $args ), 'new record' );
    $id = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
    assert_true( $id > 0, 'returns the ID' );
    same( array( "autoflowGMPReportEsign#$id" ), audit_changes( $before, audit_snapshot() ), 'adds one record' );
    same( array_merge( array( (string) $run, "run $run" ), $json( 'new', $lists ), array( null, 'NO', '{"log":"new"}' ) ),
          array_map( function ( $v ) { return $v === null ? null : (string) $v; },
                     array_values( q( $app, "SELECT autoflowID, autoflowName, $columns, eSignStatusJson, eSignStatusAll, createUpdateLogJson
                                             FROM autoflowGMPReportEsign WHERE ID = $id" )[0] ) ), 'content' );
    $ids[] = array( $id, $run );
  }
  list( list( $id, $run ), list( $id2, $run2 ) ) = $ids;
  $wrongs = array( array( $id, $run2 ), array( $id2, $run ), array( 999999, 999999 ) );

  $values = array_merge( $json( 'admin', $lists ), array( '{"to_sign":["1. A, B"]}', '{"log":"admin"}' ) );
  refuses_wrong_login( $db, 'update_gmp_review_record_by_admin', array_merge( array( $id, $run ), $values ) );
  $before = audit_snapshot();
  foreach ( $wrongs as $wrong )
    same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, 'update_gmp_review_record_by_admin', array_merge( $wrong, $values ) ), 'reassign on another run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'reassign on another run writes nothing' );
  same( config_code( 'OK' ), call_status( $db, 'update_gmp_review_record_by_admin', array_merge( array( $id, $run ), $values ) ), 'reassign' );
  same( $values, array_values( q( $app, "SELECT $columns, eSignStatusJson, createUpdateLogJson FROM autoflowGMPReportEsign WHERE ID = $id" )[0] ), 'reassigned' );
  same( 6, count( audit_changes( $before, audit_snapshot() ) ), 'reassign changes one record' );

  $signed = '{"signed":[{"1. A, B":{"Decision":"Approve"}}]}';
  refuses_wrong_login( $db, 'update_gmp_review_record_by_esigner', array( $id, $run, $signed, 'YES' ) );
  $before = audit_snapshot();
  foreach ( $wrongs as $wrong )
    same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, 'update_gmp_review_record_by_esigner', array_merge( $wrong, array( $signed, 'YES' ) ) ), 'sign another run' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'signing another run writes nothing' );
  same( config_code( 'OK' ), call_status( $db, 'update_gmp_review_record_by_esigner', array( $id, $run, $signed, 'YES' ) ), 'sign' );
  same( array( "autoflowGMPReportEsign#$id.eSignStatusAll", "autoflowGMPReportEsign#$id.eSignStatusJson" ), audit_changes( $before, audit_snapshot() ), 'signature changes' );
  same( array( $signed, 'YES' ), array_values( q( $app, "SELECT eSignStatusJson, eSignStatusAll FROM autoflowGMPReportEsign WHERE ID = $id" )[0] ), 'signature' );

  // The signed file, then the move to history
  $file = "signed \x00 file";
  $app->query( "UPDATE autoflowGMPReportEsign SET data = " . sql_literal( $app, $file ) . " WHERE ID = $id" );
  refuses_wrong_login( $db, 'new_gmp_review_history_record', array( $id ) );
  $before = audit_snapshot();
  // A previous insert on the same connection must never supply the history ID.
  q1( $db, 'SELECT LAST_INSERT_ID(987654)' );
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, 'new_gmp_review_history_record', array( 999999 ) ), 'missing source' );
  same( '0', (string)q1( $db, 'SELECT @LAST_INSERT_ID' ), 'missing source returns no ID' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'missing source copies nothing' );
  q1( $db, 'SELECT LAST_INSERT_ID(987654)' );
  same( config_code( 'OK' ), call_status( $db, 'new_gmp_review_history_record', array( $id ) ), 'history' );
  same( (string)$id, (string)q1( $db, 'SELECT @LAST_INSERT_ID' ), 'history returns the copied ID' );
  same( array( "autoflowGMPReportEsignHistory#$id" ), audit_changes( $before, audit_snapshot() ), 'copies one record' );
  $live = plain_row( $app, 'autoflowGMPReportEsign', $id );
  foreach ( $live as $column => $value )
    assert_true( $value !== null, "the live record has a value in $column" );
  same( $live, plain_row( $app, 'autoflowGMPReportEsignHistory', $id ), 'every column' );

  refuses_wrong_login( $db, 'delete_gmp_review_record_by_id', array( $id ) );
  $before = audit_snapshot();
  same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, 'delete_gmp_review_record_by_id', array( 999999 ) ), 'delete a missing record' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'a missing record deletes nothing' );
  same( config_code( 'OK' ), call_status( $db, 'delete_gmp_review_record_by_id', array( $id ) ), 'delete' );
  same( array( "autoflowGMPReportEsign#$id" ), audit_changes( $before, audit_snapshot() ), 'deletes one record' );
}

function test_the_report_record_and_its_files()
{
  $db  = audit_connect();
  $app = connect( 'app' );
  $app->query( "SET time_zone = '+00:00'" );
  $ids = array();
  foreach ( array( 0, 1 ) as $i )
  {
    $run  = audit_run();
    $args = array( $run, "run $run", 'protocol', "report-$run.pdf" );
    refuses_wrong_login( $db, 'new_autoflow_gmp_report_record', $args );
    $before = audit_snapshot();
    same( config_code( 'OK' ), call_status( $db, 'new_autoflow_gmp_report_record', $args ), 'new report' );
    $id = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
    assert_true( $id > 0, 'returns the ID' );
    same( array( "autoflowGMPReport#$id" ), audit_changes( $before, audit_snapshot() ), 'adds one report' );
    $row = q( $app, "SELECT * FROM autoflowGMPReport WHERE ID = $id" )[0];
    same( array( (string) $run, "run $run", 'protocol', "report-$run.pdf" ),
          array( (string) $row['autoflowHistoryID'], $row['autoflowHistoryName'], $row['protocolName'], $row['fileNamePdf'] ), 'content' );
    assert_recent( $row['timeCreated'], 'time' );

    $before = audit_snapshot();
    assert_true( call_status( $db, 'new_autoflow_gmp_report_record', $args ) !== config_code( 'OK' ), 'a second report for the run' );
    same( '0', (string) q1( $db, 'SELECT @LAST_INSERT_ID' ), 'a second report has no ID' );
    same( array(), audit_changes( $before, audit_snapshot() ), 'a second report writes nothing' );
    $ids[] = $id;
  }
  $run = audit_run();
  $app->query( "INSERT INTO autoflowGMPReportEsign SET autoflowID = $run" );
  $esign = $app->insert_id;
  $app->query( "INSERT INTO autoflowGMPReportEsign SET autoflowID = " . audit_run() );

  $file = "archive \x00\x01 bytes";
  foreach ( array( 'upload_gmpReportData'      => array( 'autoflowGMPReport', 'data', $ids[0] ),
                   'upload_gmpReportData_html' => array( 'autoflowGMPReport', 'html_s', $ids[0] ),
                   'upload_gmpReportEsignData' => array( 'autoflowGMPReportEsign', 'data', $esign ) ) as $name => $target )
  {
    list( $table, $column, $id ) = $target;
    refuses_wrong_login( $db, $name, array( $id, $file, md5( $file ) ) );
    $before = audit_snapshot();
    assert_true( ! in_array( call_status( $db, $name, array( $id, $file, md5( 'other' ) ) ), array( config_code( 'OK' ), config_code( 'NO_AUTOFLOW_RECORD' ) ) ), "$name damaged file" );
    same( config_code( 'NO_AUTOFLOW_RECORD' ), call_status( $db, $name, array( 999999, $file, md5( $file ) ) ), "$name missing record" );
    same( array(), audit_changes( $before, audit_snapshot() ), "$name refused" );
    same( config_code( 'OK' ), call_status( $db, $name, array( $id, $file, md5( $file ) ) ), $name );
    same( $file, q1( $app, "SELECT $column FROM $table WHERE ID = $id" ), "$name content" );
    same( array( "$table#$id.$column" ), array_values( preg_grep( '/timeCreated$/', audit_changes( $before, audit_snapshot() ), PREG_GREP_INVERT ) ), "$name changes one record" );
    same( config_code( 'OK' ), call_status( $db, $name, array( $id, $file, md5( $file ) ) ), "$name again" );
  }

  // Only an administrator clears a report
  $before = audit_snapshot();
  refuses_wrong_login( $db, 'clear_autoflowGMPReportRecord', array( $ids[0] ) );
  same( config_code( 'NOTPERMITTED' ), call_status( $db, 'clear_autoflowGMPReportRecord', array( $ids[0] ) ), 'clear by an analyst' );
  assert_true( call_status( $db, 'clear_autoflowGMPReportRecord', array( 999999 ), null, 'admin' ) !== config_code( 'OK' ), 'clear a missing report' );
  same( config_code( 'NO_AUTOFLOW_RECORD' ), (int) q1( $db, 'SELECT @US3_LAST_ERRNO' ), 'clear a missing report, last error' );
  same( array(), audit_changes( $before, audit_snapshot() ), 'nothing cleared' );
  same( config_code( 'OK' ), call_status( $db, 'clear_autoflowGMPReportRecord', array( $ids[0] ), null, 'admin' ), 'clear' );
  same( array( "autoflowGMPReport#{$ids[0]}" ), audit_changes( $before, audit_snapshot() ), 'clears one report' );
}

// Every audit table records who changed a row, through what and when, on insert and on update.
function test_audit_tables_record_who_changed_a_row()
{
  $app = connect( 'app' );
  $app->query( "SET time_zone = '+00:00'" );
  $tables = array( 'autoflowStatus' => 'autoflowID', 'autoflowHistory' => 'expID', 'autoflowFailed' => 'autoflowID', 'autoflowGMPReport' => 'autoflowHistoryID',
                   'autoflowGMPReportEsign' => 'autoflowID', 'autoflowGMPReportEsignHistory' => 'autoflowID', 'autoflowAnalysisHistory' => 'autoflowID' );
  $covered = 0;
  foreach ( $tables as $table => $column )
  {
    if ( ! q( $app, "SELECT 1 FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE() AND EVENT_OBJECT_TABLE = '$table'" ) )
      continue;
    $covered++;
    $key  = $table === 'autoflowAnalysisHistory' ? 'requestID' : 'ID';
    $last = 0;
    // acting person, session person, client; expected person and client
    foreach ( array( array( '3', '2', "'us_test'", '3', 'us_test' ), array( 'NULL', '2', "'us_test'", '2', 'us_test' ),
                     array( '3', 'NULL', 'NULL', '3', 'us3t_app' ), array( '0', '0', 'NULL', null, 'us3t_app' ) ) as $i => $c )
    {
      $id = audit_run();
      $n  = audit_run();
      $become = "SET @US3_ACTING_ID = {$c[0]}, @US3_ID = {$c[1]}, @US3_CLIENT = {$c[2]}";
      foreach ( array( 'insert', 'update' ) as $step )
      {
        $app->query( $become );
        if ( $step === 'insert' )
        {
          $extra = $table === 'autoflowAnalysisHistory' ? ", tripleName = 't', filename = 'f', aprofileGUID = UUID(), invID = 1"
                 : ( $table === 'autoflowHistory' ? ", protName = 'audit'" : '' );
          $app->query( "INSERT INTO $table SET $key = $id, $column = $n$extra" );
        }
        else
        {
          // Another person and client had the row before
          $app->query( "SET @US3_ACTING_ID = 1, @US3_ID = 1, @US3_CLIENT = 'other'" );
          $app->query( "UPDATE $table SET rowUpdatedAt = '2001-01-01', $column = " . audit_run() . " WHERE $key = $id" );
          same( array( '1', 'other' ), array_map( 'strval', array_values( q( $app, "SELECT rowUpdatedBy, rowUpdatedVia FROM $table WHERE $key = $id" )[0] ) ), "$table by another person" );
          $app->query( $become );
          $app->query( "UPDATE $table SET $column = " . audit_run() . " WHERE $key = $id" );
        }
        $row = q( $app, "SELECT rowVersion, rowUpdatedAt, rowUpdatedBy, rowUpdatedVia FROM $table WHERE $key = $id" )[0];
        assert_true( (int) $row['rowVersion'] > $last, "$table $step case $i takes a new version" );
        $last = (int) $row['rowVersion'];
        same( $c[3], $row['rowUpdatedBy'] === null ? null : (string) $row['rowUpdatedBy'], "$table $step case $i person" );
        same( $c[4], $row['rowUpdatedVia'], "$table $step case $i client" );
        assert_recent( $row['rowUpdatedAt'], "$table $step case $i time" );
      }
    }
  }
  assert_true( $covered >= 6, "$covered audit tables have triggers" );
}
