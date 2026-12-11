<?php
// Atomic investigator save (save_investigator, save_investigator_in_import, get_investigator,
// investigator_save_capabilities).
// Run with: php tests/run.php iv_
//
// The tests use their own database, loaded from this checkout plus tests/fixtures/investigator_hooks.sql
// (observation and failure injection, test only), and four logins: the application account (EXECUTE on
// the investigator allowlist only), an independent reader (SELECT only), a fixture account and the shipped
// desktop principal. Every assertion on durable state reads through the reader. Account and database
// names are unique to this file.

function iv_name()
{
  return cfg( 'db' ) . '_iv';
}

function iv_logins()
{
  return array( 'app'     => array( 'us3t_iv_app',     'iv-app-pw' ),
                'reader'  => array( 'us3t_iv_reader',  'iv-reader-pw' ),
                'fixture' => array( 'us3t_iv_fixture', 'iv-fixture-pw' ),
                'legacy'  => array( 'us3t_iv_legacy',  'iv-legacy-pw' ) );
}

function iv_allowlist()
{
  return array( 'validate_user', 'get_user_info', 'create_session', 'investigator_save_capabilities',
                'save_investigator', 'save_investigator_in_import', 'get_investigator' );
}

function iv_connect( $who = 'app', $name = null )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name ?: iv_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = iv_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, $name ?: iv_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, level, extra columns
function iv_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2, '' ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2, '' ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3, '' ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0, '' ),
    'pam'   => array( '00000000-0000-4000-8000-000000000006', 'unused-pw', 6, 2, ', authenticatePAM = 1' ),
    'off'   => array( '00000000-0000-4000-8000-000000000007', 'off-pw', 7, 2, ', account_enabled = 0' ),
  );
}

function iv_insert_people( $root )
{
  foreach ( iv_people() as $who => $p )
    $root->query( "INSERT INTO people SET personID = {$p[2]}, personGUID = '{$p[0]}', fname = '$who', lname = 'Test',
                   address = '1 Main St', city = 'Austin', state = 'TX', zip = '78701', phone = '555-0100',
                   email = '$who@example.org', organization = 'Org $who', password = " . ( $who === 'pam' ? "'__invalid__'" : "MD5( '{$p[1]}' )" ) . ", activated = 1,
                   userlevel = {$p[3]}, gmpReviewerRole = 'NONE', userNamePAM = '$who'{$p[4]}" );
}

function iv_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = iv_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/investigator_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  iv_insert_people( $root );
  foreach ( iv_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . iv_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . iv_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . iv_logins()['legacy'][0] . "'@'%'" );
  foreach ( iv_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . iv_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . iv_name() . '`' );
    foreach ( iv_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

// Resets the people and the records to the seed
function iv_seed()
{
  iv_boot();
  $f = iv_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'people', 'operationRecord', 'authSession', 'iv_obs', 'iv_fail' ) as $t )
    $f->query( "DELETE FROM `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  iv_insert_people( $f );
  $f->close();
}

function iv_json( $payload )
{
  return json_encode( $payload, JSON_UNESCAPED_SLASHES );
}

// CALL a procedure as a person (or with a given credential), returning every result set
function iv_call( $db, $proc, $who, $args = array(), $credential = null )
{
  $p   = iv_people()[ $who ];
  $all = array_merge( array( $p[0], $credential ?? $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function iv_save_sql( $db, $who, $key, $revision, $body, $entry = 'save_investigator' )
{
  $p = iv_people()[ $who ];
  return "CALL $entry(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                  array( $p[0], $p[1], 1, $key, $revision, is_array( $body ) ? iv_json( $body ) : $body ) ) ) . ')';
}

// save_investigator (or the import entry) and return its one result row
function iv_save( $db, $who, $key, $revision, $payload, $version = 1, $entry = 'save_investigator', $credential = null )
{
  $sets = iv_call( $db, $entry, $who, array( $version, $key, $revision, is_array( $payload ) ? iv_json( $payload ) : $payload ), $credential );
  assert_eq( 1, count( $sets ), "$entry returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$entry returns one row" );
  return $sets[0][0];
}

function iv_body( $who, $fields )
{
  return array( 'person_guid' => iv_people()[ $who ][0], 'fields' => (object) $fields );
}

function iv_rev( $who )
{
  return (int) iv_count( 'SELECT rowVersion FROM people WHERE personID = ' . iv_people()[ $who ][2] );
}

function iv_count( $sql )
{
  $reader = iv_connect( 'reader' );
  $n      = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

// The durable state the independent reader sees
function iv_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: iv_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $state = array(
    'people'          => q( $reader, 'SELECT * FROM people ORDER BY personID' ),
    'operationRecord' => q( $reader, 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID' ),
  );
  if ( $own )
    $reader->close();
  return $state;
}

function iv_person( $who )
{
  $reader = iv_connect( 'reader' );
  $row    = q( $reader, 'SELECT * FROM people WHERE personID = ' . iv_people()[ $who ][2] );
  $reader->close();
  return $row[0];
}

function iv_obs( $where = '1' )
{
  $reader = iv_connect( 'reader' );
  $rows   = q( $reader, "SELECT * FROM iv_obs WHERE $where ORDER BY seq" );
  $reader->close();
  return $rows;
}

function iv_clear_obs()
{
  $f = iv_connect( 'fixture' );
  $f->query( 'DELETE FROM iv_obs' );
  $f->close();
}

function iv_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = iv_connect( 'fixture' );
  $f->query( "INSERT INTO iv_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function iv_disarm()
{
  $f = iv_connect( 'fixture' );
  $f->query( 'DELETE FROM iv_fail' );
  $f->close();
}

function iv_async( $db, $sql )
{
  $db->query( $sql, MYSQLI_ASYNC );
}

function iv_reap( $db )
{
  $r    = $db->reap_async_query();
  $rows = $r instanceof mysqli_result ? $r->fetch_all( MYSQLI_ASSOC ) : array();
  if ( $r instanceof mysqli_result )
    $r->free();
  while ( $db->more_results() && $db->next_result() )
  {
    $x = $db->store_result();
    if ( $x instanceof mysqli_result )
      $x->free();
  }
  return $rows;
}

function iv_error_code( callable $fn )
{
  try
  {
    $fn();
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getCode();
  }
  return 0;
}

// The columns a contact save must never touch
function iv_protected( $row )
{
  $keep = array( 'personID', 'personGUID', 'password', 'activated', 'account_enabled', 'signup', 'clusterAuthorizations',
                 'userlevel', 'advancelevel', 'gmpReviewerRole', 'authenticatePAM', 'userNamePAM', 'username', 'country' );
  return array_intersect_key( $row, array_flip( $keep ) );
}

// ---------------------------------------------------------------------------------------------
// Characterization of the current write path: update_person, called as the desktop does
// ---------------------------------------------------------------------------------------------

function iv_legacy_update( $db, $who, $targetID, $over = array(), $newPassword = null )
{
  $newPassword = $newPassword ?? iv_people()[ $who ][1];   // the desktop passes the person's own password
  $v = array_merge( array( 'fname' => 'Fn', 'lname' => 'Ln', 'address' => 'Addr', 'city' => 'City', 'state' => 'NY',
                           'zip' => '10001', 'phone' => '555', 'email' => 'legacy@example.org', 'organization' => 'Org' ), $over );
  $sets = iv_call( $db, 'update_person', $who, array( $targetID, $v['fname'], $v['lname'], $v['address'], $v['city'], $v['state'],
                                                       $v['zip'], $v['phone'], $v['email'], $v['organization'], $newPassword ) );
  return (int) $sets[0][0]['status'];
}

function test_iv_t1_update_person_is_the_oracle_for_who_may_edit_whom()
{
  iv_seed();
  $db = iv_connect( 'legacy' );

  // Self and administrator are allowed; another analyst and a level 0 person are not
  assert_eq( 0, iv_legacy_update( $db, 'alice', 2, array( 'email' => 'a1@example.org' ) ), 'alice edits herself' );
  // The people triggers let a level 3 administrator change another person's contact fields, not the email
  assert_eq( 0, iv_legacy_update( $db, 'admin', 3, array( 'phone' => 'c1', 'email' => iv_person( 'carol' )['email'] ) ), 'an administrator edits another person' );
  assert_true( 0 !== iv_legacy_update( $db, 'admin', 3, array( 'email' => 'c1@example.org' ) ), 'an administrator cannot change another person\'s email' );
  assert_true( 0 !== iv_legacy_update( $db, 'alice', 3, array( 'email' => 'c2@example.org' ) ), 'alice cannot edit carol' );
  assert_true( 0 !== iv_legacy_update( $db, 'zero', 5, array( 'email' => 'z1@example.org' ) ), 'a level 0 person cannot edit even herself' );
  assert_true( 0 !== iv_legacy_update( $db, 'off', 7, array( 'email' => 'o1@example.org' ) ), 'a disabled account cannot edit itself' );

  // A person's own edit rewrites the password with the value passed; an administrator's edit keeps it
  iv_legacy_update( $db, 'alice', 2, array( 'email' => 'a1@example.org' ), 'changed' );
  assert_eq( md5( 'changed' ), iv_person( 'alice' )['password'], 'a self edit stores the password it is given' );
  $carol = iv_person( 'carol' )['password'];
  iv_legacy_update( $db, 'admin', 3, array( 'email' => iv_person( 'carol' )['email'] ), 'ignored' );
  assert_eq( $carol, iv_person( 'carol' )['password'], 'an administrator edit keeps the password' );
  assert_eq( '__invalid__', iv_person( 'pam' )['password'], 'sanity: PAM password placeholder' );
  iv_legacy_update( $db, 'admin', 6, array( 'email' => iv_person( 'pam' )['email'] ), 'ignored' );
  assert_eq( '__invalid__', iv_person( 'pam' )['password'], 'a PAM account keeps its placeholder' );

  // An unknown ID is reported as success; a taken email is a duplicate; a state of up to 20 characters is stored whole
  assert_eq( 0, iv_legacy_update( $db, 'admin', 999, array( 'email' => 'nobody@example.org' ) ), 'update_person reports success for an unknown person' );
  $db->query( 'CALL config()' );
  $dup = (int) q1( $db, 'SELECT @INSERTDUP' );
  assert_eq( $dup, iv_legacy_update( $db, 'admin', 3, array( 'email' => 'a1@example.org' ) ), 'a taken email is a duplicate' );
  $code = iv_error_code( function () use ( $db ) { iv_legacy_update( $db, 'admin', 3, array( 'state' => 'Texas', 'email' => iv_person( 'carol' )['email'] ) ); } );
  $stored = iv_person( 'carol' )['state'];
  assert_eq( 0, $code, 'update_person accepts a state longer than 2 characters' );
  assert_eq( 'Texas', $stored, 'update_person stores the state whole, as the column allows' );
}

// ---------------------------------------------------------------------------------------------
// Saving contact fields
// ---------------------------------------------------------------------------------------------

function test_iv_a_self_edit_changes_only_the_supplied_fields()
{
  iv_seed();
  $db     = iv_connect();
  $before = iv_person( 'alice' );
  $row    = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => '555-0199', 'organization' => 'New Org' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( 2, (int) $row['person_id'], 'person id' );
  assert_eq( iv_people()['alice'][0], $row['person_guid'], 'person guid' );
  $after = iv_person( 'alice' );
  assert_eq( '555-0199', $after['phone'], 'phone' );
  assert_eq( 'New Org', $after['organization'], 'organization' );
  foreach ( array( 'fname', 'lname', 'address', 'city', 'state', 'zip', 'email' ) as $c )
    assert_eq( $before[ $c ], $after[ $c ], "$c is not touched" );
  assert_eq( iv_protected( $before ), iv_protected( $after ), 'credentials, level and flags are not touched' );
  assert_eq( (int) $after['rowVersion'], (int) $row['revision'], 'the receipt carries the stored revision' );
  assert_true( (int) $after['rowVersion'] > (int) $before['rowVersion'], 'the revision advanced' );
  assert_eq( $before['lastLogin'], $after['lastLogin'], 'lastLogin is not written' );
}

function test_iv_every_contact_field_is_saved_and_a_contact_save_never_touches_credentials()
{
  iv_seed();
  $db     = iv_connect();
  $fields = array( 'fname' => 'F', 'lname' => 'L', 'address' => '2 Elm', 'city' => 'Dallas', 'state' => 'TXS', 'zip' => '75001',
                   'phone' => '555-1', 'email' => 'new.alice@example.org', 'organization' => 'Org Two' );
  foreach ( array( 'alice' => array( 'alice', 2 ), 'admin edits pam' => array( 'admin', 6 ), 'admin edits carol' => array( 'admin', 3 ) ) as $label => $c )
  {
    $target = $label === 'admin edits pam' ? 'pam' : ( $label === 'admin edits carol' ? 'carol' : 'alice' );
    $f      = $fields;
    // A level 3 administrator changes another person's contact fields, not the email
    $f['email'] = $c[0] === 'admin' ? iv_person( $target )['email'] : "e-$target@example.org";
    $before = iv_person( $target );
    $row    = iv_save( $db, $c[0], uuid(), iv_rev( $target ), iv_body( $target, $f ) );
    assert_eq( 'SAVED', $row['outcome'], $label );
    $after = iv_person( $target );
    foreach ( $f as $col => $v )
      assert_eq( $v, $after[ $col ], "$label: $col" );
    assert_eq( iv_protected( $before ), iv_protected( $after ), "$label: password, level, activation, PAM and roles unchanged" );
  }
  assert_eq( '__invalid__', iv_person( 'pam' )['password'], 'the PAM placeholder stays' );
  assert_eq( md5( 'analyst-pw' ), iv_person( 'alice' )['password'], 'a self edit keeps the stored password hash' );
}

function test_iv_an_edit_that_repeats_stored_values_keeps_the_revision()
{
  iv_seed();
  $db  = iv_connect();
  $rev = iv_rev( 'alice' );
  $row = iv_save( $db, 'alice', uuid(), $rev, iv_body( 'alice', array( 'city' => 'Austin', 'phone' => '555-0100' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( $rev, (int) $row['revision'], 'no value differs, so the revision stays' );
  $row2 = iv_save( $db, 'alice', uuid(), $rev, iv_body( 'alice', array( 'city' => 'Houston' ) ) );
  assert_eq( 'SAVED', $row2['outcome'], 'the next edit from the same revision still matches' );
  assert_true( (int) $row2['revision'] > $rev, 'revision advanced' );
  assert_eq( 'STALE_REVISION', iv_save( $db, 'alice', uuid(), $rev, iv_body( 'alice', array( 'city' => 'Waco' ) ) )['outcome'], 'now it is stale' );
}

function test_iv_values_the_columns_accept_are_accepted()
{
  iv_seed();
  $db    = iv_connect();
  $cases = array(
    'empty address'        => array( 'address', '' ),
    'empty phone'          => array( 'phone', '' ),
    'exact fname length'   => array( 'fname', str_repeat( 'a', 30 ) ),
    'exact lname length'   => array( 'lname', str_repeat( 'b', 30 ) ),
    'exact address length' => array( 'address', str_repeat( 'c', 255 ) ),
    'exact city length'    => array( 'city', str_repeat( 'd', 30 ) ),
    'state of 20'          => array( 'state', str_repeat( 'e', 20 ) ),
    'exact zip length'     => array( 'zip', '12345-6789' ),
    'exact phone length'   => array( 'phone', str_repeat( '5', 24 ) ),
    'exact email length'   => array( 'email', str_repeat( 'f', 51 ) . '@example.org' ),
    'exact org length'     => array( 'organization', str_repeat( 'g', 45 ) ),
    'non-ASCII text'       => array( 'lname', "M\u{fc}ller" ),
    'text with quotes'     => array( 'organization', "O'Neil \"Lab\"; --" ),
  );
  foreach ( $cases as $label => $c )
  {
    $row = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( $c[0] => $c[1] ) ) );
    assert_eq( 'SAVED', $row['outcome'], $label );
    assert_eq( $c[1], iv_person( 'alice' )[ $c[0] ], "$label stored as given" );
  }
}

function test_iv_a_taken_email_is_refused_and_changes_nothing()
{
  iv_seed();
  $db     = iv_connect();
  $before = iv_state();
  $row    = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => '1', 'email' => 'carol@example.org' ) ) );
  assert_eq( 'DUPLICATE_EMAIL', $row['outcome'], 'outcome' );
  assert_eq( null, $row['person_id'], 'no identity' );
  assert_eq( $before, iv_state(), 'the other fields and the operation record were rolled back' );
  assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), 'no transaction left open' );
  // Saving her own email again is not a duplicate
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'email' => 'alice@example.org', 'phone' => '2' ) ) )['outcome'], 'own email' );
}

// ---------------------------------------------------------------------------------------------
// Authority
// ---------------------------------------------------------------------------------------------

function test_iv_save_follows_the_same_permission_rule_as_update_person()
{
  iv_seed();
  $db     = iv_connect();
  $legacy = iv_connect( 'legacy' );
  $actors = array( 'alice', 'carol', 'admin', 'zero', 'off' );
  $n      = 0;
  foreach ( $actors as $actor )
    foreach ( array( 'alice', 'carol', 'admin', 'zero', 'pam', 'off' ) as $target )
    {
      $n++;
      $tid = iv_people()[ $target ][2];
      $old = iv_person( $target );
      $ls  = iv_legacy_update( $legacy, $actor, $tid, array( 'phone' => "legacy$n", 'email' => $old['email'] ) );
      // Put the row back so the save sees the same starting point
      $f = iv_connect( 'fixture' );
      $f->query( "UPDATE people SET phone = '{$old['phone']}', email = '{$old['email']}', fname = '{$old['fname']}', lname = '{$old['lname']}',
                  address = '{$old['address']}', city = '{$old['city']}', state = '{$old['state']}', zip = '{$old['zip']}',
                  organization = '{$old['organization']}', password = '{$old['password']}', lastLogin = " . sql_literal( $f, $old['lastLogin'] ) . " WHERE personID = $tid" );
      $f->close();
      $row = iv_save( $db, $actor, uuid(), iv_rev( $target ), iv_body( $target, array( 'phone' => "new$n" ) ) );
      assert_eq( $ls === 0 ? 'SAVED' : 'NOT_PERMITTED', $row['outcome'], "$actor edits $target: the same decision as update_person (legacy status $ls)" );
      $f = iv_connect( 'fixture' );
      $f->query( "UPDATE people SET phone = '{$old['phone']}' WHERE personID = $tid" );
      $f->close();
    }
  assert_eq( 30, $n, 'the whole matrix ran' );
}

function test_iv_refusals_change_nothing_and_do_not_reveal_whether_a_person_exists()
{
  iv_seed();
  $db     = iv_connect();
  $before = iv_state();
  $ghost  = array( 'person_guid' => uuid(), 'fields' => (object) array( 'phone' => '1' ) );
  $cases  = array(
    'carol edits alice'           => array( 'carol', iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => '1' ) ), 'NOT_PERMITTED' ),
    'alice edits an administrator' => array( 'alice', iv_rev( 'admin' ), iv_body( 'admin', array( 'phone' => '1' ) ), 'NOT_PERMITTED' ),
    'alice edits a missing person' => array( 'alice', 1, $ghost, 'NOT_PERMITTED' ),
    'the administrator edits a missing person' => array( 'admin', 1, $ghost, 'NOT_FOUND' ),
    'level 0 edits herself'       => array( 'zero', iv_rev( 'zero' ), iv_body( 'zero', array( 'phone' => '1' ) ), 'NOT_PERMITTED' ),
    'a disabled account edits itself' => array( 'off', iv_rev( 'off' ), iv_body( 'off', array( 'phone' => '1' ) ), 'NOT_PERMITTED' ),
    'a stale revision'            => array( 'alice', iv_rev( 'alice' ) + 1, iv_body( 'alice', array( 'phone' => '1' ) ), 'STALE_REVISION' ),
  );
  foreach ( $cases as $label => $c )
  {
    assert_eq( $c[3], iv_save( $db, $c[0], uuid(), $c[1], $c[2] )['outcome'], $label );
    assert_eq( $before, iv_state(), "$label: durable state unchanged" );
  }
  // A person who may not edit another cannot probe the stale revision either
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'carol', uuid(), 1, iv_body( 'alice', array( 'phone' => '1' ) ) )['outcome'], 'no revision probe' );
  // The administrator may edit another person and herself
  assert_eq( 'SAVED', iv_save( $db, 'admin', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => '9' ) ) )['outcome'], 'admin edits alice' );
  assert_eq( 'SAVED', iv_save( $db, 'admin', uuid(), iv_rev( 'admin' ), iv_body( 'admin', array( 'phone' => '9' ) ) )['outcome'], 'admin edits herself' );
}

function test_iv_a_wrong_credential_and_an_unsupported_version_are_refused_before_any_work()
{
  iv_seed();
  $db     = iv_connect();
  $before = iv_state();
  $body   = iv_body( 'alice', array( 'phone' => '1' ) );
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), $body, 1, 'save_investigator', 'wrong' )['outcome'], 'wrong credential' );
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), $body, 1, 'save_investigator', md5( 'analyst-pw' ) )['outcome'], 'the stored hash is not a credential' );
  $key = uuid();
  assert_eq( 'SAVED', iv_save( $db, 'alice', $key, iv_rev( 'alice' ), $body )['outcome'] );
  $state = iv_state();
  foreach ( array( 0, 2, 99 ) as $v )
    assert_eq( 'INCOMPATIBLE_CONTRACT', iv_save( $db, 'alice', $key, iv_rev( 'alice' ), $body, $v )['outcome'], "version $v" );
  assert_eq( $state, iv_state(), 'no mutation and no replay by an unsupported version' );
  assert_true( $before !== $state, 'sanity' );
}

function test_iv_a_session_token_is_a_credential_for_the_save_and_for_reads()
{
  iv_seed();
  $db    = iv_connect();
  $token = bin2hex( random_bytes( 32 ) );
  $p     = iv_people()['alice'];
  assert_eq( 0, (int) iv_call( $db, 'create_session', 'alice', array( $token, 600 ) )[0][0]['status'], 'a session for alice' );
  $row = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 't1' ) ), 1, 'save_investigator', $token );
  assert_eq( 'SAVED', $row['outcome'], 'save with the token' );
  assert_eq( md5( 'analyst-pw' ), iv_person( 'alice' )['password'], 'the token never becomes the password' );
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'carol', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 't2' ) ), 1, 'save_investigator', $token )['outcome'], 'alice\'s token does not authenticate carol' );
  assert_eq( 'OK', iv_call( $db, 'get_investigator', 'alice', array( $p[0] ), $token )[0][0]['outcome'], 'read with the token' );
  // The token stops working when the person's level drops below the session rule
  $f = iv_connect( 'fixture' );
  $f->query( 'UPDATE people SET userlevel = 1 WHERE personID = 2' );
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 't3' ) ), 1, 'save_investigator', $token )['outcome'], 'level below 2' );
  $f->query( 'UPDATE people SET userlevel = 2, account_enabled = 0 WHERE personID = 2' );
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 't4' ) ), 1, 'save_investigator', $token )['outcome'], 'account disabled' );
}

// ---------------------------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------------------------

function test_iv_get_investigator_returns_contact_fields_revision_and_edit_rights()
{
  iv_seed();
  $db  = iv_connect();
  $a   = iv_people()['alice'][0];
  $row = iv_call( $db, 'get_investigator', 'carol', array( $a ) )[0][0];
  assert_eq( 'OK', $row['outcome'] );
  assert_eq( array( 'alice', 'Test', '1 Main St', 'Austin', 'TX', '78701', '555-0100', 'alice@example.org', 'Org alice' ),
             array( $row['fname'], $row['lname'], $row['address'], $row['city'], $row['state'], $row['zip'], $row['phone'], $row['email'], $row['organization'] ), 'fields' );
  assert_eq( iv_rev( 'alice' ), (int) $row['revision'], 'revision' );
  assert_eq( 0, (int) $row['editable'], 'carol may not edit alice' );
  assert_eq( array( 'outcome', 'person_id', 'person_guid', 'fname', 'lname', 'address', 'city', 'state', 'zip', 'phone', 'email', 'organization', 'revision', 'editable' ),
             array_keys( $row ), 'no password, level or flag is returned' );
  assert_eq( 1, (int) iv_call( $db, 'get_investigator', 'alice', array( $a ) )[0][0]['editable'], 'alice may edit herself' );
  assert_eq( 1, (int) iv_call( $db, 'get_investigator', 'admin', array( $a ) )[0][0]['editable'], 'the administrator may edit alice' );
  assert_eq( 'NOT_FOUND', iv_call( $db, 'get_investigator', 'alice', array( uuid() ) )[0][0]['outcome'], 'unknown person' );
  assert_eq( 'NOT_PERMITTED', iv_call( $db, 'get_investigator', 'alice', array( $a ), 'wrong' )[0][0]['outcome'], 'bad credential' );
  assert_eq( 'NOT_PERMITTED', iv_call( $db, 'get_investigator', 'zero', array( $a ) )[0][0]['outcome'], 'a level 0 person is not verified' );
  // The revision it returns is the one a save expects
  $save = iv_save( $db, 'alice', uuid(), $row['revision'], iv_body( 'alice', array( 'phone' => 'r' ) ) );
  assert_eq( 'SAVED', $save['outcome'], 'save at the read revision' );
  assert_eq( (int) $save['revision'], (int) iv_call( $db, 'get_investigator', 'alice', array( $a ) )[0][0]['revision'], 'read after save' );
  assert_eq( null, q1( $db, 'SELECT @US3_COORDINATED' ), 'the coordination flag is restored' );
}

function test_iv_capabilities_list_the_supported_pairs()
{
  iv_seed();
  $db   = iv_connect();
  $caps = iv_call( $db, 'investigator_save_capabilities', 'alice', array() )[0];
  assert_eq( array( array( 'OK', 'save_investigator', 1 ), array( 'OK', 'save_investigator_in_import', 1 ) ),
             array_map( function ( $r ) { return array( $r['outcome'], $r['operation'], (int) $r['contract_version'] ); }, $caps ), 'supported pairs' );
  assert_eq( 'NOT_PERMITTED', iv_call( $db, 'investigator_save_capabilities', 'alice', array(), 'wrong' )[0][0]['outcome'], 'bad credential' );
}

// ---------------------------------------------------------------------------------------------
// Invalid requests
// ---------------------------------------------------------------------------------------------

function test_iv_invalid_requests_are_refused_without_a_write()
{
  iv_seed();
  $db   = iv_connect();
  $rev  = iv_rev( 'alice' );
  $g    = iv_people()['alice'][0];
  $ok   = array( 'phone' => '1' );
  $bad  = array(
    'unknown top-level member' => array( $rev, array( 'person_guid' => $g, 'fields' => (object) $ok, 'intent' => 'edit' ) ),
    'missing fields'           => array( $rev, array( 'person_guid' => $g ) ),
    'missing person_guid'      => array( $rev, array( 'fields' => (object) $ok ) ),
    'unknown field'            => array( $rev, iv_body( 'alice', array( 'colour' => 'red' ) ) ),
    'password field'           => array( $rev, iv_body( 'alice', array( 'password' => 'x' ) ) ),
    'userlevel field'          => array( $rev, iv_body( 'alice', array( 'userlevel' => 3 ) ) ),
    'activated field'          => array( $rev, iv_body( 'alice', array( 'activated' => 1 ) ) ),
    'account_enabled field'    => array( $rev, iv_body( 'alice', array( 'account_enabled' => 0 ) ) ),
    'authenticatePAM field'    => array( $rev, iv_body( 'alice', array( 'authenticatePAM' => 1 ) ) ),
    'gmpReviewerRole field'    => array( $rev, iv_body( 'alice', array( 'gmpReviewerRole' => 'APPROVER' ) ) ),
    'clusterAuthorizations'    => array( $rev, iv_body( 'alice', array( 'clusterAuthorizations' => 'x' ) ) ),
    'a known field and a credential field' => array( $rev, iv_body( 'alice', array( 'phone' => '1', 'userlevel' => 3 ) ) ),
    'repeated field'           => array( $rev, '{"person_guid":"' . $g . '","fields":{"phone":"1","phone":"2"}}' ),
    'no fields'                => array( $rev, iv_body( 'alice', array() ) ),
    'fields not an object'     => array( $rev, array( 'person_guid' => $g, 'fields' => array( 'phone' ) ) ),
    'field as number'          => array( $rev, iv_body( 'alice', array( 'phone' => 5 ) ) ),
    'field as null'            => array( $rev, iv_body( 'alice', array( 'phone' => null ) ) ),
    'field as array'           => array( $rev, iv_body( 'alice', array( 'phone' => array( '1' ) ) ) ),
    'fname too long'           => array( $rev, iv_body( 'alice', array( 'fname' => str_repeat( 'a', 31 ) ) ) ),
    'lname too long'           => array( $rev, iv_body( 'alice', array( 'lname' => str_repeat( 'a', 31 ) ) ) ),
    'address too long'         => array( $rev, iv_body( 'alice', array( 'address' => str_repeat( 'a', 256 ) ) ) ),
    'city too long'            => array( $rev, iv_body( 'alice', array( 'city' => str_repeat( 'a', 31 ) ) ) ),
    'state too long'           => array( $rev, iv_body( 'alice', array( 'state' => str_repeat( 'a', 21 ) ) ) ),
    'zip too long'             => array( $rev, iv_body( 'alice', array( 'zip' => str_repeat( '1', 11 ) ) ) ),
    'phone too long'           => array( $rev, iv_body( 'alice', array( 'phone' => str_repeat( '5', 25 ) ) ) ),
    'email too long'           => array( $rev, iv_body( 'alice', array( 'email' => str_repeat( 'f', 52 ) . '@example.org' ) ) ),
    'organization too long'    => array( $rev, iv_body( 'alice', array( 'organization' => str_repeat( 'g', 46 ) ) ) ),
    'bad person_guid'          => array( $rev, array( 'person_guid' => 'not-a-guid', 'fields' => (object) $ok ) ),
    'person_guid as number'    => array( $rev, array( 'person_guid' => 2, 'fields' => (object) $ok ) ),
    'not JSON'                 => array( $rev, '{"person_guid":' ),
    'JSON array'               => array( $rev, '[]' ),
    'no revision'              => array( null, iv_body( 'alice', $ok ) ),
  );
  foreach ( $bad as $label => $c )
  {
    $before = iv_state();
    assert_eq( 'INVALID_PAYLOAD', iv_save( $db, 'alice', uuid(), $c[0], $c[1] )['outcome'], $label );
    assert_eq( $before, iv_state(), "$label: durable state unchanged" );
  }
  assert_eq( 'INVALID_PAYLOAD', iv_save( $db, 'alice', 'not-a-key', $rev, iv_body( 'alice', $ok ) )['outcome'], 'bad request key' );
  $sets = multi( $db, 'CALL save_investigator( ' . sql_literal( $db, $g ) . ", 'analyst-pw', 1, '" . uuid() . "', $rev, NULL )" );
  assert_eq( 'INVALID_PAYLOAD', $sets[0][0]['outcome'], 'NULL payload' );
  // Text that is stored as given: the digest and the write agree for padding and case
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), $rev, iv_body( 'alice', array( 'city' => '  Padded  ' ) ) )['outcome'], 'padding is kept' );
  assert_eq( '  Padded  ', iv_person( 'alice' )['city'], 'padding stored' );
  // A person_guid in capitals names the same person
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), array( 'person_guid' => strtoupper( $g ), 'fields' => (object) array( 'phone' => 'UP' ) ) )['outcome'], 'GUID case' );
}

// ---------------------------------------------------------------------------------------------
// Retry, conflict, races
// ---------------------------------------------------------------------------------------------

function test_iv_retry_with_the_same_key_commits_once()
{
  iv_seed();
  $db   = iv_connect();
  $key  = uuid();
  $body = iv_body( 'alice', array( 'phone' => '777', 'city' => 'Plano' ) );
  $rev  = iv_rev( 'alice' );
  $one  = iv_save( $db, 'alice', $key, $rev, $body );
  assert_eq( 'SAVED', $one['outcome'] );
  $state = iv_state();
  $two   = iv_save( $db, 'alice', $key, $rev, $body );
  assert_eq( 'REPLAYED', $two['outcome'], 'retry outcome' );
  assert_eq( array( $one['person_id'], $one['person_guid'], $one['revision'] ), array( $two['person_id'], $two['person_guid'], $two['revision'] ), 'original result' );
  assert_eq( $state, iv_state(), 'no new write' );
  // After a later edit moved the revision on, the retry still returns the original receipt
  iv_save( $db, 'alice', uuid(), $one['revision'], iv_body( 'alice', array( 'phone' => 'later' ) ) );
  $three = iv_save( $db, 'alice', $key, $rev, $body );
  assert_eq( 'REPLAYED', $three['outcome'], 'late retry' );
  assert_eq( (int) $one['revision'], (int) $three['revision'], 'the original revision' );
  assert_eq( 'later', iv_person( 'alice' )['phone'], 'the retry did not write again' );
  // Another person with the same key gets a conflict
  assert_eq( 'KEY_CONFLICT', iv_save( $db, 'carol', $key, $rev, $body )['outcome'], 'another person cannot replay the key' );
  // Present authority is checked before the original result is shown
  $f = iv_connect( 'fixture' );
  $f->query( 'UPDATE people SET userlevel = 1 WHERE personID = 2' );
  assert_eq( 'NOT_PERMITTED', iv_save( $db, 'alice', $key, $rev, $body )['outcome'], 'a retry after the authority is gone is refused' );
}

function test_iv_same_key_with_changed_contents_conflicts()
{
  iv_seed();
  $db   = iv_connect();
  $key  = uuid();
  $rev  = iv_rev( 'alice' );
  $body = iv_body( 'alice', array( 'phone' => '1', 'city' => 'A' ) );
  assert_eq( 'SAVED', iv_save( $db, 'alice', $key, $rev, $body )['outcome'] );
  $state = iv_state();
  $cases = array(
    'changed value'      => array( $rev, iv_body( 'alice', array( 'phone' => '2', 'city' => 'A' ) ) ),
    'changed field set'  => array( $rev, iv_body( 'alice', array( 'phone' => '1' ) ) ),
    'extra field'        => array( $rev, iv_body( 'alice', array( 'phone' => '1', 'city' => 'A', 'zip' => '1' ) ) ),
    'changed target'     => array( $rev, iv_body( 'carol', array( 'phone' => '1', 'city' => 'A' ) ) ),
    'changed revision'   => array( $rev + 1, $body ),
    'an empty text for an absent field' => array( $rev, iv_body( 'alice', array( 'phone' => '1', 'city' => 'A', 'zip' => '' ) ) ),
  );
  foreach ( $cases as $label => $c )
    assert_eq( 'KEY_CONFLICT', iv_save( $db, 'alice', $key, $c[0], $c[1] )['outcome'], $label );
  assert_eq( $state, iv_state(), 'state unchanged by the conflicts' );
}

// The MyISAM observation tables take table locks for a whole statement, so a statement that waits on a
// row lock while it fires a trigger would hold them against the other session. The claim INSERT is such a
// statement, so the races run without the operationRecord insert trigger.
function iv_without_claim_trigger( callable $fn )
{
  $root = iv_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS iv_ai_operationRecord' );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER iv_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL iv_hook( 'operationRecord', 'I' )" );
  }
}

function test_iv_concurrent_identical_requests_commit_once()
{
  iv_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      iv_seed();
      $a   = iv_connect();
      $b   = iv_connect();
      $sql = iv_save_sql( $a, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => "race$round" ) ) );
      iv_async( $a, $sql );
      iv_async( $b, $sql );
      $ra = iv_reap( $a )[0];
      $rb = iv_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( array( $ra['person_id'], $ra['revision'] ), array( $rb['person_id'], $rb['revision'] ), "round $round same identity and revision" );
      assert_eq( 1, iv_count( 'SELECT COUNT(*) FROM operationRecord' ), "round $round one record" );
    }
  } );
}

function test_iv_racing_edits_from_one_revision_commit_one()
{
  iv_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      iv_seed();
      $rev = iv_rev( 'alice' );
      $a   = iv_connect();
      $b   = iv_connect();
      iv_async( $a, iv_save_sql( $a, 'alice', uuid(), $rev, iv_body( 'alice', array( 'city' => 'FromA' ) ) ) );
      iv_async( $b, iv_save_sql( $b, 'admin', uuid(), $rev, iv_body( 'alice', array( 'zip' => '99999' ) ) ) );
      $ra = iv_reap( $a )[0];
      $rb = iv_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
      $p = iv_person( 'alice' );
      if ( $ra['outcome'] === 'SAVED' )
        assert_eq( array( 'FromA', '78701' ), array( $p['city'], $p['zip'] ), 'winner A only' );
      else
        assert_eq( array( 'Austin', '99999' ), array( $p['city'], $p['zip'] ), 'winner B only' );
      $win = $ra['outcome'] === 'SAVED' ? $ra : $rb;
      assert_eq( (int) $win['revision'], (int) $p['rowVersion'], 'winner revision is stored' );
    }
  } );
}

// A copy of the SQL with the person lock removed must lose an update: the racing test above can fail.
function test_iv_negative_control_without_the_person_lock_both_racing_edits_commit()
{
  $src = cfg( 'sqldir' );
  $tmp = sys_get_temp_dir() . '/us3_iv_nolock_' . getmypid();
  mkdir( $tmp );
  foreach ( array_merge( glob( "$src/*.sql" ), glob( "$src/*.tsv" ) ) as $f )
    copy( $f, "$tmp/" . basename( $f ) );
  $sql    = file_get_contents( "$tmp/us3_investigator_save_procs.sql" );
  $needle = "FROM   people WHERE personID = l_target_id AND personGUID = l_target_guid FOR UPDATE;";
  assert_true( strpos( $sql, $needle ) !== false, 'the lock statement is where the control expects it' );
  file_put_contents( "$tmp/us3_investigator_save_procs.sql", str_replace( $needle, "FROM   people WHERE personID = l_target_id AND personGUID = l_target_guid;", $sql ) );

  $name = cfg( 'db' ) . '_ivnl';
  load_instance( $name, null, $tmp );
  $root = connect( 'root' );
  $root->select_db( $name );
  iv_insert_people( $root );
  $both = 0;
  for ( $round = 0; $round < 10 && $both === 0; $round++ )
  {
    $rev = (int) q1( $root, 'SELECT rowVersion FROM people WHERE personID = 2' );
    $a   = iv_connect( 'root', $name );
    $b   = iv_connect( 'root', $name );
    iv_async( $a, iv_save_sql( $a, 'alice', uuid(), $rev, iv_body( 'alice', array( 'city' => "A$round" ) ) ) );
    iv_async( $b, iv_save_sql( $b, 'admin', uuid(), $rev, iv_body( 'alice', array( 'zip' => "9000$round" ) ) ) );
    $o = array( iv_reap( $a )[0]['outcome'], iv_reap( $b )[0]['outcome'] );
    if ( $o === array( 'SAVED', 'SAVED' ) )
      $both++;
  }
  $root->query( "DROP DATABASE `$name`" );
  foreach ( glob( "$tmp/*" ) as $f )
    unlink( $f );
  rmdir( $tmp );
  assert_true( $both > 0, 'without the lock both edits from one revision committed in some round (lost update)' );
}

// ---------------------------------------------------------------------------------------------
// All or nothing, attribution, transaction modes
// ---------------------------------------------------------------------------------------------

function test_iv_failure_after_each_write_leaves_the_previous_state()
{
  foreach ( array( array( 'operationRecord', 1 ), array( 'people', 1 ), array( 'operationRecord', 2 ) ) as $pt )
  {
    list( $tbl, $n ) = $pt;
    iv_seed();
    $db     = iv_connect();
    $rev    = iv_rev( 'alice' );
    $body   = iv_body( 'alice', array( 'city' => 'Replaced', 'phone' => '000', 'organization' => 'Gone' ) );
    $before = iv_state();
    iv_arm( $tbl, $n );
    $row = iv_save( $db, 'alice', uuid(), $rev, $body );
    assert_eq( 'WRITE_FAILED', $row['outcome'], "failing write $n on $tbl: outcome" );
    assert_eq( null, $row['person_id'], "$tbl#$n no identity" );
    assert_eq( $before, iv_state(), "$tbl#$n: the previous person, no new revision, no operation record" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$tbl#$n: no transaction left open" );
    iv_disarm();
    assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), $rev, $body )['outcome'], "$tbl#$n: a clean retry saves" );
  }
}

function test_iv_an_observer_sees_only_complete_states_during_the_save()
{
  iv_seed();
  $db     = iv_connect();
  $obs    = iv_connect( 'reader' );
  $before = iv_state();
  iv_arm( 'people', 1, 'sleep', 3 );
  iv_async( $db, iv_save_sql( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'city' => 'Mid', 'phone' => 'Mid' ) ) ) );
  // The observation table is locked for the whole sleeping statement, so wait on the process list instead
  $root     = iv_connect( 'root' );
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && ! $asleep )
  {
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep'" );
    usleep( 50000 );
  }
  assert_true( $asleep > 0, 'the save reached its person write' );
  assert_eq( $before, iv_state( $obs ), 'during the open transaction the observer sees the previous state only' );
  assert_eq( 'SAVED', iv_reap( $db )[0]['outcome'], 'save finishes' );
  iv_disarm();
  assert_eq( 'Mid', iv_person( 'alice' )['city'], 'the committed state is complete' );
}

function test_iv_every_write_is_attributed_to_the_verified_person()
{
  iv_seed();
  $db       = iv_connect();
  $conn     = (int) q1( $db, 'SELECT CONNECTION_ID()' );
  $expected = array( array( 'operationRecord', 'I', 'claim' ), array( 'people', 'U', 'update_person' ), array( 'operationRecord', 'U', 'record' ) );
  $check = function ( $label, $actor, $from ) use ( $conn, $expected ) {
    $rows = iv_obs( "seq > $from" );
    assert_eq( $expected, array_map( function ( $r ) { return array( $r['tbl'], $r['op'], $r['stage'] ); }, $rows ), "$label: the write set is exactly the expected one" );
    foreach ( $rows as $r )
    {
      assert_eq( $actor, (int) $r['actor'], "$label: {$r['tbl']} {$r['op']} carries the verified person" );
      assert_eq( $conn, (int) $r['conn_id'], "$label: the connection" );
      assert_eq( 'us3t_iv_app', $r['sql_login'], "$label: the SQL login is distinct from the person" );
    }
  };
  $seq = function () { $r = iv_obs(); return $r ? (int) end( $r )['seq'] : 0; };
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $from = $seq();
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'x1' ) ) )['outcome'] );
  $check( 'alice', 2, $from );
  $from = $seq();
  assert_eq( 'SAVED', iv_save( $db, 'admin', uuid(), iv_rev( 'carol' ), iv_body( 'carol', array( 'phone' => 'x2' ) ) )['outcome'] );
  $check( 'admin edits carol', 4, $from );
  $reader = iv_connect( 'reader' );
  assert_eq( array( 2, 4 ), array( (int) q1( $reader, 'SELECT rowUpdatedBy FROM people WHERE personID = 2' ), (int) q1( $reader, 'SELECT rowUpdatedBy FROM people WHERE personID = 3' ) ),
             'stored attribution follows the verified person, not the session\'s acting id' );
  assert_eq( 3, (int) q1( $db, 'SELECT @US3_ACTING_ID' ), 'the session\'s acting id is restored' );
  assert_eq( null, q1( $db, 'SELECT @s1_verified_actor' ), 'the mirror is cleared on exit' );
}

function test_iv_the_standalone_entry_refuses_an_active_transaction()
{
  iv_seed();
  $db = iv_connect();
  $db->query( 'START TRANSACTION' );
  $before = iv_state();
  $row    = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'tx' ) ) );
  assert_eq( 'TRANSACTION_ACTIVE', $row['outcome'], 'standalone refused before any write' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction was not ended' );
  $db->query( 'ROLLBACK' );
  $row = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'tx' ) ), 1, 'save_investigator_in_import' );
  assert_eq( 'TRANSACTION_REQUIRED', $row['outcome'], 'import refused without a transaction' );
  assert_eq( $before, iv_state(), 'nothing written' );
  $db->query( 'SET autocommit = 0' );
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'ac' ) ) )['outcome'], 'autocommit off, no active transaction' );
  $db->query( 'SET autocommit = 1' );
  assert_eq( 'ac', iv_person( 'alice' )['phone'], 'and it committed' );
}

function test_iv_an_import_save_rolls_back_with_its_parent()
{
  iv_seed();
  $db     = iv_connect();
  $before = iv_state();
  $db->query( 'SET @US3_COORDINATED = 1' );
  $db->query( 'START TRANSACTION' );
  $row = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'imp' ) ), 1, 'save_investigator_in_import' );
  assert_eq( 'SAVED', $row['outcome'], 'the import entry saves' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'it left the transaction open' );
  assert_eq( $before, iv_state(), 'nothing is visible before the outer commit' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, iv_state(), 'the person, revision and record are gone' );

  // A failing write inside the import entry undoes only its own writes
  $db->query( 'START TRANSACTION' );
  $first = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'city' => 'First' ) ), 1, 'save_investigator_in_import' );
  assert_eq( 'SAVED', $first['outcome'], 'first import save' );
  iv_arm( 'people', 1 );
  $fail = iv_save( $db, 'alice', uuid(), $first['revision'], iv_body( 'alice', array( 'city' => 'Second' ) ), 1, 'save_investigator_in_import' );
  iv_disarm();
  assert_eq( 'WRITE_FAILED', $fail['outcome'], 'second save fails' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, iv_state(), 'the outer rollback removes everything' );

  $db->query( 'START TRANSACTION' );
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'city' => 'Kept' ) ), 1, 'save_investigator_in_import' )['outcome'] );
  $db->query( 'COMMIT' );
  assert_eq( 'Kept', iv_person( 'alice' )['city'], 'committed by the caller' );
}

function test_iv_a_lost_import_transaction_is_reported_and_the_connection_stays_clean()
{
  iv_seed();
  $db = iv_connect();
  $db->query( 'SET @US3_COORDINATED = 7' );
  $db->query( 'SET @US3_ACTING_ID = 2' );
  $db->query( 'START TRANSACTION' );
  iv_arm( 'people', 1, 'dead' );
  $row = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'city' => 'Lost' ) ), 1, 'save_investigator_in_import' );
  iv_disarm();
  $db->query( 'ROLLBACK' );
  assert_eq( 'TRANSACTION_LOST', $row['outcome'], 'a deadlock error in an import is reported as lost' );
  assert_eq( 7, (int) q1( $db, 'SELECT @US3_COORDINATED' ), 'the coordination state is restored' );
  assert_eq( 2, (int) q1( $db, 'SELECT @US3_ACTING_ID' ), 'the acting person is restored' );
  assert_eq( 1213, (int) q1( $db, 'SELECT @US3_LAST_ERRNO' ), 'the original error is kept' );
  assert_eq( 'Austin', iv_person( 'alice' )['city'], 'nothing committed' );
}

// ---------------------------------------------------------------------------------------------
// Grants
// ---------------------------------------------------------------------------------------------

function test_iv_the_execute_only_account_saves_and_cannot_write_directly()
{
  iv_seed();
  $db  = iv_connect();
  $row = iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'grant' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'save under the allowlist' );
  assert_eq( 'OK', iv_call( $db, 'get_investigator', 'alice', array( iv_people()['alice'][0] ) )[0][0]['outcome'], 'read under the allowlist' );

  $before = iv_state();
  foreach ( array( 'INSERT INTO people ( personGUID, email, password, userNamePAM ) VALUES ( UUID(), \'x@y\', \'p\', \'x\' )',
                   'UPDATE people SET userlevel = 3', 'UPDATE people SET password = \'x\'', 'DELETE FROM people',
                   'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, iv_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  assert_eq( 1142, iv_error_code( function () use ( $db ) { $db->query( 'SELECT password FROM people' ); } ), 'the person table is not readable' );
  foreach ( array( 'update_person' => array( 2, 'a', 'b', 'c', 'd', 'NY', '1', '2', 'x@example.org', 'o', 'pw' ), 'new_person' => array( 'a', 'b', 'c', 'd', 'NY', '1', '2', 'x@example.org', uuid(), 'o', 'pw' ),
                   'delete_person' => array( 3 ) ) as $proc => $args )
    assert_eq( 1370, iv_error_code( function () use ( $db, $proc, $args ) { iv_call( $db, $proc, 'alice', $args ); } ), "$proc is refused (routine permission denied)" );
  assert_eq( 1370, iv_error_code( function () use ( $db ) {
    iv_call( $db, 'investigator_save_core', 'alice', array( 'standalone', 1, uuid(), 1, '{}' ) ); } ), 'the shared body is not callable' );
  assert_eq( $before, iv_state(), 'refused calls changed nothing' );
  // The shipped desktop principal can still call the legacy procedures (pre-cutover state)
  assert_eq( 0, iv_legacy_update( iv_connect( 'legacy' ), 'alice', 2, array( 'email' => 'still@example.org' ) ), 'the legacy account can still call update_person' );
}


function test_iv_save_applies_the_people_triggers_to_an_administrator_editing_another_person()
{
  iv_seed();
  $db  = iv_connect();
  $old = iv_person( 'carol' );
  $row = iv_save( $db, 'admin', uuid(), iv_rev( 'carol' ), iv_body( 'carol', array( 'email' => 'viaSave@example.org' ) ) );
  assert_eq( 'NOT_PERMITTED', $row['outcome'], 'a level 3 administrator cannot change another person\'s email through the save either' );
  assert_eq( $old['email'], iv_person( 'carol' )['email'], 'and nothing was written' );
  $row = iv_save( $db, 'admin', uuid(), iv_rev( 'carol' ), iv_body( 'carol', array( 'phone' => 'viaSave' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'a contact field is allowed' );
}
