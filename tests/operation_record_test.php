<?php
// operationRecord: a retry with the same operation ID resolves through the first attempt.

function op_insert( $db, $id )
{
  $db->query( "INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID, client, requestSHA256 )
               VALUES ( '$id', 'test.op', '[]', 2, 2, 'test', SHA2( 'request', 256 ) )" );
}

function test_a_second_attempt_waits_then_reads_the_committed_receipt()
{
  $id = uuid();
  $a  = connect();
  $b  = connect();
  $a->query( 'START TRANSACTION' );
  op_insert( $a, $id );

  // The second attempt blocks on the first's uncommitted row
  $b->query( 'SET SESSION innodb_lock_wait_timeout = 1' );
  $b->query( 'START TRANSACTION' );
  $waited = false;
  try
  {
    op_insert( $b, $id );
  }
  catch ( mysqli_sql_exception $e )
  {
    $waited = ( $e->getCode() === 1205 );
  }
  assert_true( $waited, 'second attempt waits for the first' );
  $b->query( 'ROLLBACK' );

  $a->query( "UPDATE operationRecord SET receipt = '{\"ok\":1}' WHERE operationID = '$id'" );
  $a->query( 'COMMIT' );

  // Once the first committed, the retry gets a duplicate key and reads the receipt
  $dup = false;
  try
  {
    op_insert( $b, $id );
  }
  catch ( mysqli_sql_exception $e )
  {
    $dup = ( $e->getCode() === 1062 );
  }
  assert_true( $dup, 'retry sees the committed attempt' );
  assert_eq( '{"ok":1}', q1( $b, "SELECT receipt FROM operationRecord WHERE operationID = '$id'" ), 'receipt' );
}

function test_a_rolled_back_attempt_leaves_no_record_and_the_retry_proceeds()
{
  $id = uuid();
  $a  = connect();
  $a->query( 'START TRANSACTION' );
  op_insert( $a, $id );
  $a->query( 'ROLLBACK' );
  assert_eq( 0, q1( $a, "SELECT COUNT(*) FROM operationRecord WHERE operationID = '$id'" ), 'nothing left' );
  op_insert( connect(), $id );
  assert_eq( 1, q1( $a, "SELECT COUNT(*) FROM operationRecord WHERE operationID = '$id'" ), 'retry recorded' );
}
