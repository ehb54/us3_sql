<?php
// The saves work in a database whose collation is not the charset's default, as the provisioning roles create it.
// Run: php tests/run.php collation

function cl_name()
{
  return cfg( 'db' ) . '_cl';
}

function cl_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name = cl_name();
  putenv( 'US3_TEST_DB_COLLATION=utf8mb4_unicode_ci' );
  try
  {
    load_instance( $name );
  }
  finally
  {
    putenv( 'US3_TEST_DB_COLLATION' );
  }
  $root = connect( 'root' );
  $root->select_db( $name );
  $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated, userlevel,
                                      gmpReviewerRole, userNamePAM )
                 VALUES ( 2, '00000000-0000-4000-8000-000000000002', 'alice', 'Test', 'alice@example.org',
                          MD5( 'analyst-pw' ), 1, 2, 'NONE', 'alice' )" );
  $root->close();
  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . cl_name() . '`' );
  } );
}

// A payload whose intent is a valid one followed by spaces and a letter reaches the intent comparison
// in each save and is refused there, instead of failing on a collation mismatch.
function test_cl_the_intent_check_refuses_by_exact_text_whatever_the_database_collation()
{
  cl_boot();
  $db = connect( 'root' );
  $db->select_db( cl_name() );
  $db->set_charset( 'utf8mb4' );
  $g       = '00000000-0000-4000-8000-0000000c0001';
  $payload = array(
    'save_project' => array( 'intent' => 'create  x', 'project_guid' => $g, 'owner_id' => 2, 'fields' => (object) array() ),
    'save_buffer'  => array( 'intent' => 'create  x', 'buffer_guid' => $g, 'owner_id' => 2, 'fields' => (object) array(), 'components' => array() ),
    'save_analyte' => array( 'intent' => 'create  x', 'analyte_guid' => $g, 'owner_id' => 2, 'fields' => (object) array(), 'extinction' => null ),
    'save_model'   => array( 'intent' => 'create  x' ),
  );
  foreach ( $payload as $proc => $body )
  {
    $db->query( 'SET @US3_LAST_ERROR = NULL' );
    $res = $db->query( "CALL $proc( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 1, '" . uuid() . "', NULL, "
                       . sql_literal( $db, json_encode( $body, JSON_UNESCAPED_SLASHES ) ) . ')' );
    while ( $db->more_results() )
      $db->next_result();
    assert_eq( 'intent must be create or edit', q1( $db, 'SELECT @US3_LAST_ERROR' ), "$proc refusal reason" );
  }
}

function cl_save( $db, $proc, $revision, $body )
{
  $res = $db->query( "CALL $proc( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 1, '" . uuid() . "', "
                     . ( $revision === null ? 'NULL' : (int) $revision ) . ', '
                     . sql_literal( $db, json_encode( $body, JSON_UNESCAPED_SLASHES ) ) . ')' );
  $row = $res->fetch_assoc();
  $res->free();
  while ( $db->more_results() )
    $db->next_result();
  return $row;
}

// Saving an analyte's extinction profile a second time compares the stored profile text with the new text.
function test_cl_an_analyte_edit_compares_its_profile_text_in_a_unicode_ci_database()
{
  cl_boot();
  $db = connect( 'root' );
  $db->select_db( cl_name() );
  $db->set_charset( 'utf8mb4' );
  $g    = uuid();
  $ext  = array( an_pair( '260', '3' ), an_pair( '280', '4' ) );
  $row  = cl_save( $db, 'save_analyte', null, an_body( 'create', $g, 2, an_fields(), $ext ) );
  assert_eq( 'SAVED', $row['outcome'], 'create: ' . q1( $db, 'SELECT @US3_LAST_ERROR' ) );
  $row2 = cl_save( $db, 'save_analyte', $row['revision'], an_edit_body( $g, array(), $ext ) );
  assert_eq( 'SAVED', $row2['outcome'], 'edit with the same profile: ' . q1( $db, 'SELECT @US3_LAST_ERROR' ) );
}

// The Optima run creation and the run-creation cores work in a unicode_ci instance, as the installer creates it.
function test_cl_the_optima_run_creation_works_in_a_unicode_ci_database()
{
  $main = cfg( 'db' );
  $tests = preg_grep( '/^test_(optima_run_|ocd_)/', get_defined_functions()['user'] );
  assert_true( count( $tests ) >= 10, 'the run-creation tests are loaded' );
  putenv( 'US3_TEST_DB_COLLATION=utf8mb4_unicode_ci' );
  cfg( 'db', $main . '_ci' );
  try
  {
    setup_database();
    putenv( 'US3_TEST_DB_COLLATION' );
    foreach ( $tests as $t )
    {
      try
      {
        $t();
      }
      catch ( Throwable $e )
      {
        throw new TestFailure( "$t: " . $e->getMessage() );
      }
    }
  }
  finally
  {
    putenv( 'US3_TEST_DB_COLLATION' );
    teardown_database();
    cfg( 'db', $main );
  }
}
