<?php
// The aggregate version: shared vectors, and changes seen on a live database.
require_once __DIR__ . '/aggregate_version.php';

function test_aggregate_version_vectors_are_reproduced()
{
  $file = json_decode( file_get_contents( __DIR__ . '/aggregate_version_vectors.json' ), true );
  assert_eq( 'agg-v1', $file['format'], 'format' );
  foreach ( $file['vectors'] as $v )
  {
    if ( isset( $v['generated'] ) )
    {
      $rows = array();
      for ( $k = 1; $k <= 100000; $k++ )
        $rows[] = array( $k, $k );
      $tables = array( array( 'experiment', array( array( 1, 1 ) ) ), array( 'rawData', $rows ) );
    }
    else
    {
      $tables = array();
      foreach ( $v['tables'] as $t )
        $tables[] = array( $t['table'], $t['rows'] );
    }
    $bytes = agg_bytes( $v['aggregate'], $tables );
    if ( isset( $v['bytes'] ) )
      assert_eq( $v['bytes'], $bytes, "{$v['name']} bytes" );
    if ( isset( $v['byteLength'] ) )
      assert_eq( $v['byteLength'], strlen( $bytes ), "{$v['name']} length" );
    assert_eq( $v['sha256'], hash( 'sha256', $bytes ), $v['name'] );
  }
}

function test_every_manifest_aggregate_can_be_read()
{
  $db = connect();
  $aggregates = array();
  foreach ( manifest_rows() as $r )
    $aggregates[ $r['aggregate'] ] = true;
  foreach ( array_keys( $aggregates ) as $a )
    assert_eq( 64, strlen( agg_version( $db, $a, 1 ) ), "$a reads" );
}

function test_aggregate_version_changes_on_every_kind_of_child_change()
{
  $db  = connect();
  $app = connect( 'app' );
  $app->query( "INSERT INTO buffer ( bufferGUID, description ) VALUES ( UUID(), 'av-buffer' )" );
  $buf = $app->insert_id;
  $app->query( "INSERT INTO bufferPerson ( bufferID, personID ) VALUES ( $buf, 2 )" );

  $seen = array( agg_version( $db, 'buffer', $buf ) );
  $step = function ( $sql, $what ) use ( $db, $app, $buf, &$seen ) {
    $app->query( $sql );
    $v = agg_version( $db, 'buffer', $buf );
    assert_true( $v !== end( $seen ), "$what changes the version" );
    $seen[] = $v;
  };
  $step( "INSERT INTO buffercosedLink ( bufferID, cosedComponentGUID ) VALUES ( $buf, UUID() )", 'co-sedimenting component insert' );
  $step( "UPDATE buffercosedLink SET name = 'component' WHERE bufferID = $buf", 'co-sedimenting component update' );
  $step( "DELETE FROM buffercosedLink WHERE bufferID = $buf", 'co-sedimenting component delete' );
  $step( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( $buf, 1, 1.0 )", 'child insert' );
  $step( "UPDATE bufferLink SET concentration = 1.0 WHERE bufferID = $buf", 'child update to the same value' );
  $step( "INSERT INTO extinctionProfile ( componentID, componentType, valueType ) VALUES ( $buf, 'Buffer', 'absorbance' )", 'typed child insert' );
  $step( "DELETE FROM extinctionProfile WHERE componentID = $buf AND componentType = 'Buffer'", 'child delete' );
  $beforeDelete = end( $seen );
  $step( "DELETE FROM bufferLink WHERE bufferID = $buf", 'child delete' );
  $step( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( $buf, 1, 1.0 )", 'reinsert of the same key' );
  assert_true( end( $seen ) !== $beforeDelete, 'a reinserted row with the same key and values differs from the deleted one' );
  // A cascade delete fires no trigger, but the row count changes
  $app->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $app->query( "INSERT INTO bufferComponent ( units, description, gradientForming ) VALUES ( 'mM', 'av-comp', 0 )" );
  $comp = $app->insert_id;
  $step( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( $buf, $comp, 2.0 )", 'second child' );
  $step( "DELETE FROM bufferComponent WHERE bufferComponentID = $comp", 'cascade delete' );

  // A change to another buffer does not change this one
  $app->query( "INSERT INTO buffer ( bufferGUID, description ) VALUES ( UUID(), 'av-other' )" );
  $other = $app->insert_id;
  $before = agg_version( $db, 'buffer', $buf );
  $app->query( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( $other, 1, 1.0 )" );
  assert_eq( $before, agg_version( $db, 'buffer', $buf ), 'other aggregate' );
}

function test_claim_changes_leave_the_version_unchanged()
{
  $db = connect();
  list( $run, $req ) = new_run();
  $run_v = agg_version( $db, 'gmpRun', $run );
  $ana_v = agg_version( $db, 'gmpAnalysis', $run );
  claim( $db, 'claim_take', 'analyst', 'esigning', $run, uuid() );
  claim( $db, 'claim_take', 'analyst', 'analysisFitmen', $req, uuid() );
  claim( $db, 'claim_take', 'analyst', 'analysisABDE', $run, uuid() );
  assert_eq( $run_v, agg_version( $db, 'gmpRun', $run ), 'run aggregate' );
  assert_eq( $ana_v, agg_version( $db, 'gmpAnalysis', $run ), 'analysis aggregate' );

  connect( 'app' )->query( "UPDATE autoflow SET label = 'changed' WHERE ID = $run" );
  assert_true( $run_v !== agg_version( $db, 'gmpRun', $run ), 'a data change still shows' );
}

function test_out_of_order_commits_change_the_version()
{
  // Two children, read; one writer takes a lower sequence value and commits after another
  // writer's higher one. Count and highest version end where they were; the hash does not.
  $db  = connect();
  $app = connect( 'app' );
  $app->query( "INSERT INTO buffer ( bufferGUID, description ) VALUES ( UUID(), 'av-order' )" );
  $buf = $app->insert_id;
  $app->query( "INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration ) VALUES ( $buf, 1, 1.0 ), ( $buf, 2, 1.0 )" );

  $a = connect( 'app' );
  $b = connect( 'app' );
  $a->query( 'START TRANSACTION' );
  $a->query( "UPDATE bufferLink SET concentration = 3.0 WHERE bufferID = $buf AND bufferComponentID = 1" );
  $b->query( "UPDATE bufferLink SET concentration = 4.0 WHERE bufferID = $buf AND bufferComponentID = 2" );

  $countMax = function () use ( $db, $buf ) {
    return q( $db, "SELECT COUNT(*) n, MAX( rowVersion ) m FROM bufferLink WHERE bufferID = $buf" )[0];
  };
  $cm1 = $countMax();
  $v1  = agg_version( $db, 'buffer', $buf );
  $a->query( 'COMMIT' );

  assert_eq( $cm1, $countMax(), 'count and highest version did not move' );
  assert_true( $v1 !== agg_version( $db, 'buffer', $buf ), 'the aggregate version did' );
}
