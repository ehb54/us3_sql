<?php
// A routine created under a utf8mb4 connection writes a bare numeric variable or parameter
// into JSON_OBJECT or JSON_ARRAY as a string, so each must be wrapped, as in CAST( x AS SIGNED ).

function json_numbers_args( $text, $i )
{
  $depth = 0;
  $cur   = '';
  $out   = array();
  $quote = null;
  for ( $n = strlen( $text ); $i < $n; $i++ )
  {
    $c = $text[ $i ];
    if ( $quote !== null )
    {
      if ( $c === $quote )
        $quote = null;
    }
    elseif ( $c === "'" || $c === '"' )
      $quote = $c;
    elseif ( $c === '(' )
      $depth++;
    elseif ( $c === ')' && $depth-- === 0 )
    {
      $out[] = trim( $cur );
      return $out;
    }
    elseif ( $c === ',' && $depth === 0 )
    {
      $out[] = trim( $cur );
      $cur   = '';
      continue;
    }
    $cur .= $c;
  }
  return $out;
}

// Returns "file: routine: names" for every bare numeric variable passed to JSON_OBJECT or JSON_ARRAY.
function json_numbers_bare_variables( $file )
{
  $num = '(?:TINYINT|SMALLINT|MEDIUMINT|INT|INTEGER|BIGINT|DECIMAL|NUMERIC|DOUBLE|FLOAT|REAL|BOOL|BOOLEAN|BIT|YEAR)\b';
  $sql = preg_replace( array( '#/\*.*?\*/#s', '/(--|#)[^\n]*/' ), ' ', file_get_contents( $file ) );
  preg_match_all( '/CREATE\s+(?:DEFINER\s*=\s*\S+\s+)?(?:PROCEDURE|FUNCTION)\s+`?(\w+)`?\s*\(((?:[^()]|\([^()]*\))*)\)(.*?)\n\s*END\s*(?:\$\$|\/\/)/si',
                  $sql, $routines, PREG_SET_ORDER );
  $found = array();
  foreach ( $routines as $r )
  {
    preg_match_all( "/(\\w+)\\s+$num/i", $r[2], $p );
    preg_match_all( "/DECLARE\\s+([\\w\\s,]+?)\\s+$num/i", $r[3], $d );
    $names = array_map( 'strtolower', $p[1] );
    foreach ( $d[1] as $list )
      $names = array_merge( $names, array_map( 'trim', explode( ',', strtolower( $list ) ) ) );

    preg_match_all( '/\bJSON_(OBJECT|ARRAY)\s*\(/i', $r[3], $calls, PREG_OFFSET_CAPTURE | PREG_SET_ORDER );
    foreach ( $calls as $c )
    {
      $args = json_numbers_args( $r[3], $c[0][1] + strlen( $c[0][0] ) );
      $vals = strtoupper( $c[1][0] ) === 'OBJECT'
            ? array_values( array_filter( $args, function ( $k ) { return $k % 2 == 1; }, ARRAY_FILTER_USE_KEY ) )
            : $args;
      $bare = array_filter( $vals, function ( $v ) use ( $names ) { return in_array( strtolower( trim( $v, '` ' ) ), $names, true ); } );
      if ( $bare )
        $found[] = basename( $file ) . ": {$r[1]}: " . implode( ', ', $bare );
    }
  }
  return $found;
}

function test_json_numbers_rule_finds_a_bare_variable()
{
  $f = tempnam( sys_get_temp_dir(), 'json' );
  file_put_contents( $f, "DELIMITER \$\$\nCREATE PROCEDURE p( IN p_name VARCHAR(16), IN p_id INT )\nBEGIN\n  DECLARE l_n, l_m INT;\n"
                       . "  SELECT JSON_OBJECT( 'id', p_id, 'n', CAST( l_n AS SIGNED ) ), JSON_ARRAY( l_m );\nEND\$\$\n" );
  $found = json_numbers_bare_variables( $f );
  unlink( $f );
  assert_eq( 2, count( $found ), 'bare variables found' );
}

function test_json_numbers_no_routine_passes_a_bare_numeric_variable()
{
  $found = array();
  foreach ( glob( dirname( __DIR__ ) . '/*.sql' ) as $f )
    $found = array_merge( $found, json_numbers_bare_variables( $f ) );
  assert_eq( array(), $found, 'numeric variables passed to JSON_OBJECT or JSON_ARRAY without CAST' );
}
