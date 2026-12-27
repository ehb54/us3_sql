<?php
// The status numbers the procedures return are defined once, at the top of us3_procedures.sql. The desktop keeps
// its own copy, so this checks that no two SQL names share a number and, with US3_DESKTOP_DIR set to an
// ultrascan3 checkout, that the desktop's numbers agree with them.

// name => number, for the statuses of 100 and up
function sql_status_codes()
{
  preg_match_all( '/SET\s+@([A-Z_]+)\s*=\s*(\d+);/', file_get_contents( dirname( __DIR__ ) . '/us3_procedures.sql' ), $m, PREG_SET_ORDER );
  $codes = array();
  foreach ( $m as $row )
    if ( (int) $row[2] >= 100 && strpos( $row[1], 'US3_' ) !== 0 && $row[1] !== 'LAST_INSERT_ID' )
      $codes[ $row[1] ] = (int) $row[2];
  return $codes;
}

// DataInUse and DATA_IN_USE name the same status
function status_key( $name )
{
  return strtoupper( str_replace( '_', '', $name ) );
}

function test_no_two_status_names_share_a_number()
{
  $seen = array();
  foreach ( sql_status_codes() as $name => $n )
  {
    assert_true( !isset( $seen[$n] ), "$name and " . ( $seen[$n] ?? '' ) . " both use $n" );
    $seen[$n] = $name;
  }
}

function test_the_desktop_status_numbers_agree_with_the_procedures()
{
  $dir = getenv( 'US3_DESKTOP_DIR' );
  if ( !$dir )
  {
    echo "skip test_the_desktop_status_numbers_agree_with_the_procedures: US3_DESKTOP_DIR is not set\n";
    return;
  }
  $byNumber = array_flip( sql_status_codes() );
  $byKey = array();
  foreach ( sql_status_codes() as $name => $n )
    $byKey[ status_key( $name ) ] = $n;

  // The shared enum: every number it lists is one the procedures define
  preg_match_all( '/^\s*([A-Z_0-9]+)\s*=\s*(\d+),/m', file_get_contents( "$dir/utils/ius_db2.h" ), $m, PREG_SET_ORDER );
  foreach ( $m as $row )
    if ( (int) $row[2] >= 100 && (int) $row[2] < 999 )
      assert_true( isset( $byNumber[ (int) $row[2] ] ), "IUS_DB2::$row[1] = $row[2] is not a status the procedures define" );

  // US_DataDelete: a name the procedures define must have their number, and any other must not reuse one
  preg_match_all( '/static constexpr int\s+([A-Za-z0-9]+)\s*=\s*(\d{3});/', file_get_contents( "$dir/utils/us_data_delete.h" ), $m, PREG_SET_ORDER );
  foreach ( $m as $row )
  {
    $key = status_key( $row[1] );
    if ( isset( $byKey[$key] ) )
      assert_eq( $byKey[$key], (int) $row[2], "US_DataDelete::$row[1] differs from the procedures" );
    else
      assert_true( !isset( $byNumber[ (int) $row[2] ] ), "US_DataDelete::$row[1] = $row[2] collides with " . ( $byNumber[ (int) $row[2] ] ?? '' ) );
  }
}

function test_the_project_and_claim_statuses_keep_their_published_numbers()
{
  $codes = sql_status_codes();
  $expected = array( 'PROJECT_IN_USE' => 556, 'CLAIM_BUSY' => 567, 'CLAIM_EXPIRED' => 568, 'CLAIM_LEGACY' => 569, 'CLAIM_NOT_HELD' => 570, 'CLAIM_BAD_STAGE' => 571 );
  foreach ( $expected as $name => $n )
    assert_eq( $n, $codes[$name] ?? null, "$name" );
}
