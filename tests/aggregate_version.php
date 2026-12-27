<?php
// Reference implementation of the aggregate version ("agg-v1"), read from the manifest.
// The C++ library and the PHP helper implement the same encoding and check it against
// tests/aggregate_version_vectors.json.

function manifest_rows()
{
  static $rows = null;
  if ( $rows === null )
  {
    $rows   = array();
    $header = null;
    foreach ( file( dirname( __DIR__ ) . '/us3_row_version_tables.tsv', FILE_IGNORE_NEW_LINES ) as $line )
    {
      if ( $line === '' || $line[0] === '#' )
        continue;
      $cols = explode( "\t", $line );
      if ( $header === null )
        $header = $cols;
      else
        $rows[] = array_combine( $header, $cols );
    }
  }
  return $rows;
}

// The aggregate's tables in manifest order, without claim tables.
function aggregate_tables( $aggregate )
{
  $tables = array();
  foreach ( manifest_rows() as $r )
    if ( $r['aggregate'] === $aggregate && strpos( $r['options'], 'claim' ) === false )
      $tables[] = $r;
  return $tables;
}

function agg_field( $v )
{
  if ( $v === null )
    return '0:';
  $s = (string) $v;
  if ( ! preg_match( '/^(0|[1-9][0-9]*)$/', $s ) )
    throw new InvalidArgumentException( "not an unsigned integer: $s" );
  return strlen( $s ) . ':' . $s;
}

// $tables: list of [name, rows]; each row is a list of key values followed by rowVersion,
// already in primary-key order. Returns the bytes that are hashed.
function agg_bytes( $aggregate, $tables )
{
  $b = "agg-v1\n$aggregate\n";
  foreach ( $tables as $t )
  {
    list( $name, $rows ) = $t;
    $b .= "$name\n" . count( $rows ) . "\n";
    foreach ( $rows as $row )
      $b .= implode( ',', array_map( 'agg_field', $row ) ) . "\n";
  }
  return $b;
}

// Reads the aggregate's rows on $db and returns its version (hex SHA-256).
// $lock adds FOR UPDATE, as a commit does under its locks.
function agg_version( $db, $aggregate, $rootID, $lock = false )
{
  $ctx = hash_init( 'sha256' );
  hash_update( $ctx, "agg-v1\n$aggregate\n" );
  foreach ( aggregate_tables( $aggregate ) as $t )
  {
    $keys  = $t['key'];
    $where = str_replace( '?', (string) (int) $rootID, $t['predicate'] );
    $sql   = "SELECT $keys, rowVersion FROM {$t['table']} WHERE $where ORDER BY $keys" . ( $lock ? ' FOR UPDATE' : '' );
    $rows  = $db->query( $sql )->fetch_all( MYSQLI_NUM );
    hash_update( $ctx, "{$t['table']}\n" . count( $rows ) . "\n" );
    foreach ( $rows as $row )
      hash_update( $ctx, implode( ',', array_map( 'agg_field', $row ) ) . "\n" );
  }
  return hash_final( $ctx );
}
