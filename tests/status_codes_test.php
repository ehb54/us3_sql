<?php
// The status numbers the procedures return are defined once, at the top of us3_procedures.sql. The desktop keeps
// its own copy, so this checks that no two SQL names share a number and, with US3_DESKTOP_DIR set to an
// ultrascan3 checkout, that the desktop's numbers agree with them.

function sql_status_codes()
{
  preg_match_all( '/SET\s+@([A-Z_]+)\s*=\s*(\d+);/', file_get_contents( dirname( __DIR__ ) . '/us3_procedures.sql' ), $m, PREG_SET_ORDER );
  $codes = array();
  foreach ( $m as $row )
    if ( (int) $row[2] >= 100 && strpos( $row[1], 'US3_' ) !== 0 && $row[1] !== 'LAST_INSERT_ID' )
      $codes[ $row[1] ] = (int) $row[2];
  return $codes;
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
    return;
  $sql = array_flip( sql_status_codes() );

  // The shared enum: every number it lists is one the procedures define
  $db2 = file_get_contents( "$dir/utils/ius_db2.h" );
  preg_match_all( '/^\s*([A-Z_0-9]+)\s*=\s*(\d+),/m', $db2, $m, PREG_SET_ORDER );
  foreach ( $m as $row )
    if ( (int) $row[2] >= 100 && (int) $row[2] < 999 )
      assert_true( isset( $sql[ (int) $row[2] ] ), "IUS_DB2::$row[1] = $row[2] is not a status the procedures define" );

  // US_DataDelete names its numbers in CamelCase: a name the procedures define must have their number, and any other must not reuse one
  $named = sql_status_codes();
  preg_match_all( '/static constexpr int\s+([A-Za-z]+)\s*=\s*(\d{3});/', file_get_contents( "$dir/utils/us_data_delete.h" ), $m, PREG_SET_ORDER );
  foreach ( $m as $row )
  {
    $name = strtoupper( preg_replace( '/(?<!^)([A-Z])/', '_$1', $row[1] ) );
    if ( isset( $named[$name] ) )
      assert_eq( $named[$name], (int) $row[2], "US_DataDelete::$row[1] and $name differ" );
    else
      assert_true( !isset( $sql[ (int) $row[2] ] ), "US_DataDelete::$row[1] = $row[2] collides with " . ( $sql[ (int) $row[2] ] ?? '' ) );
  }
}
