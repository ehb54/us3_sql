<?php
// A routine created under a utf8mb4 connection writes a numeric variable, parameter, user variable or
// stored function result into JSON_OBJECT or JSON_ARRAY as a string, so each must be wrapped, as in CAST( x AS SIGNED ).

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

// Returns "file: routine: values" for every such value passed bare to JSON_OBJECT or JSON_ARRAY in the files.
function json_numbers_bare_variables( $files )
{
  $num  = '(?:TINYINT|SMALLINT|MEDIUMINT|INT|INTEGER|BIGINT|DECIMAL|NUMERIC|DOUBLE|FLOAT|REAL|BOOL|BOOLEAN|BIT|YEAR)\b';
  $head = '/CREATE\s+(?:DEFINER\s*=\s*\S+\s+)?(?:PROCEDURE|FUNCTION)\s+`?(\w+)`?\s*\(((?:[^()]|\([^()]*\))*)\)';
  $sql  = array();
  $funcs = array();
  foreach ( $files as $f )
  {
    $sql[ $f ] = preg_replace( array( '#/\*.*?\*/#s', '/(--|#)[^\n]*/' ), ' ', file_get_contents( $f ) );
    preg_match_all( str_replace( '(?:PROCEDURE|FUNCTION)', 'FUNCTION', $head ) . "\\s*RETURNS\\s+$num/i", $sql[ $f ], $m );
    $funcs = array_merge( $funcs, array_map( 'strtolower', $m[1] ) );
  }
  $found = array();
  foreach ( $sql as $file => $text )
  {
    preg_match_all( $head . '(.*?)\n\s*END\s*(?:\$\$|\/\/)/si', $text, $routines, PREG_SET_ORDER );
    foreach ( $routines as $r )
    {
      preg_match_all( "/(\\w+)\\s+$num/i", $r[2], $p );
      preg_match_all( "/DECLARE\\s+([\\w\\s,]+?)\\s+$num/i", $r[3], $d );
      $names = array_map( 'strtolower', $p[1] );
      foreach ( $d[1] as $list )
        $names = array_merge( $names, array_map( 'trim', explode( ',', strtolower( $list ) ) ) );
      $bare = function ( $v ) use ( $names, $funcs )
      {
        $v = trim( $v, '` ' );
        if ( $v === '' )
          return false;
        if ( $v[0] === '@' || in_array( strtolower( $v ), $names, true ) )
          return true;
        return preg_match( '/^(\w+)\s*\(.*\)$/s', $v, $m ) && in_array( strtolower( $m[1] ), $funcs, true )
               && substr_count( $v, '(' ) === substr_count( $v, ')' );
      };

      preg_match_all( '/\bJSON_(OBJECT|ARRAY)\s*\(/i', $r[3], $calls, PREG_OFFSET_CAPTURE | PREG_SET_ORDER );
      foreach ( $calls as $c )
      {
        $args = json_numbers_args( $r[3], $c[0][1] + strlen( $c[0][0] ) );
        $vals = strtoupper( $c[1][0] ) === 'OBJECT'
              ? array_values( array_filter( $args, function ( $k ) { return $k % 2 == 1; }, ARRAY_FILTER_USE_KEY ) )
              : $args;
        $hits = array_filter( $vals, $bare );
        if ( $hits )
          $found[] = basename( $file ) . ": {$r[1]}: " . implode( ', ', $hits );
      }
    }
  }
  return $found;
}

function test_json_numbers_rule_finds_a_bare_variable()
{
  $f = tempnam( sys_get_temp_dir(), 'json' );
  file_put_contents( $f, "DELIMITER \$\$\nCREATE FUNCTION f_n() RETURNS INT DETERMINISTIC\nBEGIN\n  RETURN 1;\nEND\$\$\n"
                       . "CREATE PROCEDURE p( IN p_name VARCHAR(16), IN p_id INT )\nBEGIN\n  DECLARE l_n, l_m INT;\n"
                       . "  SELECT JSON_OBJECT( 'id', p_id, 'n', CAST( l_n AS SIGNED ), 'name', p_name ), JSON_ARRAY( l_m, @x, f_n() );\nEND\$\$\n" );
  $found = json_numbers_bare_variables( array( $f ) );
  unlink( $f );
  assert_eq( array( basename( $f ) . ': p: p_id', basename( $f ) . ': p: l_m, @x, f_n()' ), $found, 'bare values found' );
}

function test_json_numbers_no_routine_passes_a_bare_numeric_variable()
{
  assert_eq( array(), json_numbers_bare_variables( glob( dirname( __DIR__ ) . '/*.sql' ) ),
             'numeric values passed to JSON_OBJECT or JSON_ARRAY without CAST' );
}
