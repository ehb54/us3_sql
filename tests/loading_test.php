<?php
// Loading paths: counter reset after data, and mysqldump restore.

function root_in( $name )
{
  $root = connect( 'root' );
  $root->select_db( $name );
  return $root;
}

function test_counter_reset_raises_the_sequence_and_live_ids_above_loaded_data()
{
  $name = cfg( 'db' ) . '_load';
  // Data loaded before the triggers keeps its versions, as an import does
  load_instance( $name, function ( $name ) {
    $db = root_in( $name );
    $db->query( "INSERT INTO lab ( labGUID, name, rowVersion ) VALUES ( UUID(), 'imported', 5000 )" );
    $db->query( "INSERT INTO autoflowHistory ( ID, protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType )
                 VALUES ( 900, 'p', 'r', 'REPORT', 'NO', 'NO', 'YES', 'NO', 'VELOCITY' )" );
    $db->query( "INSERT INTO autoflowAnalysisHistory ( requestID, tripleName, filename, aprofileGUID, invID, autoflowID )
                 VALUES ( 700, 't', 'f', UUID(), 2, 900 )" );
    $db->query( "INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, eSignStatusAll ) VALUES ( 600, 900, 'NO' )" );
  } );

  $db = root_in( $name );
  assert_eq( 5000, (int) q1( $db, "SELECT rowVersion FROM lab WHERE name = 'imported'" ), 'imported version kept' );
  $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'new' )" );
  assert_true( q1( $db, "SELECT rowVersion FROM lab WHERE name = 'new'" ) > 5000, 'new versions above imported ones' );

  $db->query( "INSERT INTO autoflow ( protName, runName, status, corrRadii, expAborted, gmpRun, devRecord, expType )
               VALUES ( 'p', 'r', 'LIVE_UPDATE', 'NO', 'NO', 'YES', 'NO', 'VELOCITY' )" );
  assert_true( $db->insert_id > 900, 'new run ID above history' );
  $db->query( "INSERT INTO autoflowAnalysis ( tripleName, filename, aprofileGUID, invID, autoflowID ) VALUES ( 't', 'f', UUID(), 2, 1 )" );
  assert_true( $db->insert_id > 700, 'new analysis ID above history' );
  $db->query( "INSERT INTO autoflowGMPReportEsign ( autoflowID, eSignStatusAll ) VALUES ( 1, 'NO' )" );
  assert_true( $db->insert_id > 600, 'new e-sign ID above history' );

  // Running it again lowers nothing
  $before = (int) q1( $db, 'SELECT NEXT VALUE FOR us3_row_version_seq' );
  mysql_cli( $name, cfg( 'sqldir' ) . '/us3_counter_reset.sql' );
  assert_true( (int) q1( $db, 'SELECT NEXT VALUE FOR us3_row_version_seq' ) > $before, 'sequence not lowered' );

  $db->query( "DROP DATABASE `$name`" );
}

function test_mysqldump_restore_keeps_triggers_versions_and_sequence()
{
  $src  = cfg( 'db' ) . '_dump_src';
  $dst  = cfg( 'db' ) . '_dump_dst';
  load_instance( $src );
  $db = root_in( $src );
  $db->query( "SET @US3_ACTING_ID = 2, @US3_CLIENT = 'test/dump'" );
  $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'dumped' )" );
  $row = q( $db, "SELECT rowVersion, rowUpdatedBy, rowUpdatedVia FROM lab WHERE name = 'dumped'" )[0];

  $file = sys_get_temp_dir() . "/us3_dump_" . getmypid() . ".sql";
  $dump = env( 'US3_TEST_MYSQLDUMP', 'mysqldump' ) . ' -h' . escapeshellarg( cfg( 'host' ) ) . ' -P' . (int) cfg( 'port' )
        . ' -uroot -p' . escapeshellarg( cfg( 'rootpw' ) ) . " --single-transaction --routines --triggers $src > " . escapeshellarg( $file );
  exec( $dump . ' 2>&1', $out, $rc );
  assert_eq( 0, $rc, 'mysqldump: ' . implode( "\n", $out ) );

  $root = connect( 'root' );
  $root->query( "DROP DATABASE IF EXISTS `$dst`" );
  $root->query( "CREATE DATABASE `$dst`" );
  mysql_cli( $dst, $file );
  unlink( $file );

  $db = root_in( $dst );
  assert_eq( $row, q( $db, "SELECT rowVersion, rowUpdatedBy, rowUpdatedVia FROM lab WHERE name = 'dumped'" )[0], 'versions and attribution kept' );
  assert_eq( q1( root_in( $src ), "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = '$src'" ),
             q1( $db, "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = '$dst'" ), 'triggers kept' );
  $db->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'after-restore' )" );
  assert_true( q1( $db, "SELECT rowVersion FROM lab WHERE name = 'after-restore'" ) > $row['rowVersion'], 'sequence restored above the data' );

  $root->query( "DROP DATABASE `$src`" );
  $root->query( "DROP DATABASE `$dst`" );
}
