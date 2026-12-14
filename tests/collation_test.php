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
  $prev = getenv( 'US3_TEST_DB_COLLATION' );
  putenv( 'US3_TEST_DB_COLLATION=utf8mb4_unicode_ci' );
  try
  {
    load_instance( $name );
  }
  finally
  {
    // Put back the suite's own setting, which the later instance loads use
    putenv( $prev === false ? 'US3_TEST_DB_COLLATION' : "US3_TEST_DB_COLLATION=$prev" );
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

// Text columns whose collation is not the database's, ignoring JSON (utf8mb4_bin LONGTEXT by type).
function cl_foreign_collations( $db, $schema, $collation )
{
  return q( $db, "SELECT CONCAT( TABLE_NAME, '.', COLUMN_NAME, ' ', COLLATION_NAME ) AS col
                    FROM information_schema.COLUMNS
                   WHERE TABLE_SCHEMA = '$schema' AND COLLATION_NAME IS NOT NULL
                     AND COLLATION_NAME <> '$collation'
                     AND NOT ( COLLATION_NAME = 'utf8mb4_bin' AND DATA_TYPE = 'longtext' )
                   ORDER BY col" );
}

// Every text column of an instance created with the standard takes the standard.
function test_cl_an_instance_created_with_the_standard_has_one_collation()
{
  cl_boot();
  $db = connect( 'root' );
  assert_eq( array(), cl_foreign_collations( $db, cl_name(), 'utf8mb4_unicode_ci' ), 'columns off the standard' );
}

// The registry and job databases are created with the standard.
function test_cl_the_registry_and_job_databases_are_created_with_the_standard_collation()
{
  $db = connect( 'root' );
  foreach ( array( 'gfac', 'newus3' ) as $schema )
  {
    $name = cfg( 'db' ) . "_$schema";
    $sql  = str_replace( "`$schema`", "`$name`", file_get_contents( cfg( 'sqldir' ) . "/$schema/$schema.sql" ) );
    $file = tempnam( sys_get_temp_dir(), 'cl' );
    file_put_contents( $file, $sql );
    try
    {
      $db->query( "DROP DATABASE IF EXISTS `$name`" );
      mysql_cli( '', $file );
      if ( $schema === 'gfac' )
        mysql_cli( $name, cfg( 'sqldir' ) . '/gfac/gfac_dispatch.sql' );
      assert_eq( 'utf8mb4_unicode_ci', q1( $db, "SELECT DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA
                                                  WHERE SCHEMA_NAME = '$name'" ), "$schema database collation" );
      assert_eq( array(), cl_foreign_collations( $db, $name, 'utf8mb4_unicode_ci' ), "$schema columns off the standard" );
    }
    finally
    {
      unlink( $file );
      $db->query( "DROP DATABASE IF EXISTS `$name`" );
    }
  }
}

// us3.sql gives a database created with the server's latin1 default the standard, and the routines and
// triggers take it whatever client charset loads them.
function test_cl_a_latin1_created_instance_loaded_by_a_latin1_client_takes_the_standard_collation()
{
  $name = cfg( 'db' ) . '_cl1';
  $dir  = cfg( 'sqldir' );
  $db   = connect( 'root' );
  $db->query( "DROP DATABASE IF EXISTS `$name`" );
  $db->query( "CREATE DATABASE `$name` DEFAULT CHARACTER SET latin1 COLLATE latin1_swedish_ci" );
  try
  {
    $latin1 = "--default-character-set=latin1 $name";
    mysql_cli( "--init-command='SET FOREIGN_KEY_CHECKS=0' $latin1", "$dir/us3.sql" );
    mysql_cli( $latin1, "$dir/us3_procedures.sql" );
    mysql_cli( $latin1, "$dir/us3_counter_reset.sql" );
    mysql_cli( $latin1, "$dir/us3_row_version_triggers.sql" );
    // Each routine file reloaded on its own, as some tools load them
    preg_match_all( '/^SOURCE\s+(\S+)/m', file_get_contents( "$dir/us3_procedures.sql" ), $files );
    foreach ( $files[1] as $file )
      mysql_cli( $latin1, "$dir/$file" );
    assert_eq( 'utf8mb4_unicode_ci', q1( $db, "SELECT DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA
                                                WHERE SCHEMA_NAME = '$name'" ), 'database collation' );
    assert_eq( array(), cl_foreign_collations( $db, $name, 'utf8mb4_unicode_ci' ), 'columns off the standard' );
    assert_eq( array(), q( $db, "SELECT CONCAT( ROUTINE_NAME, ' ', COLLATION_CONNECTION ) AS r FROM information_schema.ROUTINES
                                  WHERE ROUTINE_SCHEMA = '$name' AND COLLATION_CONNECTION <> 'utf8mb4_unicode_ci'
                                  ORDER BY r" ), 'routines off the standard' );
    assert_eq( array(), q( $db, "SELECT CONCAT( TRIGGER_NAME, ' ', COLLATION_CONNECTION ) AS t FROM information_schema.TRIGGERS
                                  WHERE TRIGGER_SCHEMA = '$name' AND COLLATION_CONNECTION <> 'utf8mb4_unicode_ci'
                                  ORDER BY t" ), 'triggers off the standard' );
  }
  finally
  {
    $db->query( "DROP DATABASE IF EXISTS `$name`" );
  }
}
