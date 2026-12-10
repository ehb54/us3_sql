<?php
// Runs every test_* function in tests/*_test.php against a fresh disposable database.
// Usage: php tests/run.php [filter]
require __DIR__ . '/lib.php';

$filter = isset( $argv[1] ) ? $argv[1] : '';
$before = get_defined_functions()['user'];
foreach ( glob( __DIR__ . '/*_test.php' ) as $f )
  require $f;
$tests = array_values( array_filter( array_diff( get_defined_functions()['user'], $before ),
  function ( $f ) use ( $filter ) { return strpos( $f, 'test_' ) === 0 && ( $filter === '' || strpos( $f, $filter ) !== false ); } ) );

setup_database();
$failed = 0;
foreach ( $tests as $t )
{
  try
  {
    $t();
    echo "ok   $t\n";
  }
  catch ( Throwable $e )
  {
    $failed++;
    echo "FAIL $t: " . $e->getMessage() . "\n";
  }
}
teardown_database();
echo count( $tests ) - $failed . " passed, $failed failed\n";
exit( $failed ? 1 : 0 );
