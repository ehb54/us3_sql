<?php
// Slice 6, host operations and instance provisioning: the PAM identity name that host grants are made
// for, and the audit procedures the host pages call. Builds on the account fixture (accounts 101..108:
// level 0,1,2,3,4,5,9,0). 4.2 stored any text as a PAM name and had no host audit.

function s6_audit( $action )
{
  return q( connect( 'app' ), "SELECT * FROM access_audit WHERE action = '$action' ORDER BY auditID" );
}

function s6_pam_ok( $name )
{
  return (int) q1( connect( 'app' ), 'SELECT us3_pam_name_ok( ' . sql_literal( connect( 'app' ), $name ) . ' )' );
}

function test_the_pam_name_check_accepts_logins_and_refuses_text_that_could_change_other_accounts()
{
  acct_fixture();
  // Still as in 4.2: an email, a login, a dotted or hyphenated name
  foreach ( array( 'jane@example.org', 'jdoe', 'j.doe-2', 'j_doe', 'a+b@example.org' ) as $good )
    assert_eq( 1, s6_pam_ok( $good ), "valid: $good" );
  // 4.2 stored and later interpolated these into CREATE USER / GRANT / DROP USER
  foreach ( array( "x'; DROP USER 'us3php", "o'brien@example.org", 'a\\b', 'a b', 'a;b', 'a`b', 'a"b', 'a%b', '', '-lead' ) as $bad )
    assert_eq( 0, s6_pam_ok( $bad ), "refused: $bad" );
  assert_eq( 0, s6_pam_ok( str_repeat( 'a', 64 ) ), 'longer than the column' );
  // Service accounts and the names the instance's own accounts end with
  foreach ( array( 'root', 'ROOT', 'mysql', 'us3php', 'gfac', 'lims3_admin', 'limsadmin', 'grants', 'superuser', 'new_us3user',
                   'us3_notice', 'public', 'uslims3_x_web', 'abc_sec' ) as $reserved )
    assert_eq( 0, s6_pam_ok( $reserved ), "service name: $reserved" );
}

function test_an_editor_cannot_store_a_pam_name_that_reaches_a_service_account()
{
  acct_fixture();
  $app = connect( 'app' );
  // 4.2: account_update stored whatever text the editor sent, and the web tier then ran DROP USER on it
  foreach ( array( "x'; DROP USER 'us3php", 'root', 'gfac' ) as $name )
  {
    assert_eq( 404, acct_update( $app, 105, 102, array( 'pam' => 1, 'pamname' => $name ) ), "refused: $name" );
    assert_eq( 'u102', q1( $app, 'SELECT userNamePAM FROM people WHERE personID = 102' ), 'unchanged' );
  }
  // A valid name is stored as before
  assert_eq( 0, acct_update( $app, 105, 102, array( 'pam' => 0, 'pamname' => 'jdoe' ) ), 'valid name' );
  assert_eq( 'jdoe', q1( $app, 'SELECT userNamePAM FROM people WHERE personID = 102' ) );
  // Not setting the PAM fields never looks at the name
  assert_eq( 0, acct_update( $app, 105, 102, array( 'phone' => '1' ) ), 'profile edit' );
}

function test_an_account_with_an_old_unusable_pam_name_can_still_be_edited_but_not_renamed_to_another()
{
  acct_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE people SET userNamePAM = 'o''brien@example.org' WHERE personID = 102" );
  $app = connect( 'app' );
  // The stored name is left alone, so editing the person's other fields works as in 4.2
  assert_eq( 0, acct_update( $app, 105, 102, array( 'phone' => '9', 'pam' => 1, 'pamname' => "o'brien@example.org" ) ), 'same name' );
  // Changing it to another unusable name is refused
  assert_eq( 404, acct_update( $app, 105, 102, array( 'pam' => 1, 'pamname' => "p'q" ) ), 'other bad name' );
  assert_eq( 0, acct_update( $app, 105, 102, array( 'pam' => 1, 'pamname' => 'obrien' ) ), 'a good name' );
}

function test_creating_an_account_refuses_a_bad_pam_name_only_when_pam_is_set()
{
  acct_fixture();
  $app = connect( 'app' );
  $tok = token_for( 101 );
  $create = function ( $email, $pam, $set ) use ( $app, $tok ) {
    return (int) multi( $app, "CALL account_create( '$tok', 'N', 'M', 'o', 'a', 'c', 's', 'z', 'k', 'p', " . sql_literal( $app, $email ) . ', '
                              . sql_literal( $app, $pam ) . ", 0, NULL, $set, 0 )" )[0][0]['status'];
  };
  // 4.2 created it; with PAM off it still does
  assert_eq( 0, $create( "q'1@example.org", "q'1@example.org", 0 ), 'PAM not set' );
  assert_eq( 404, $create( "q'2@example.org", "q'2@example.org", 1 ), 'PAM set, name unusable' );
  assert_eq( 0, (int) q1( $app, "SELECT COUNT(*) FROM people WHERE email = 'q''2@example.org'" ), 'no row left' );
  assert_eq( 0, $create( 'q3@example.org', 'q3@example.org', 1 ), 'PAM set, good name' );
}

function test_only_a_host_operator_writes_the_support_sql_audit()
{
  access_reset();
  $sha = hash( 'sha256', 'SELECT 1' );
  // 4.2 wrote nothing for a statement run in the support page
  assert_eq( array(), s6_audit( 'HOST_SQL' ), 'nothing before' );
  foreach ( array( 101 => 201, 102 => 201, 103 => 201, 104 => 201, 105 => 201, 107 => 201, 108 => 201 ) as $actor => $status )
    assert_eq( $status, astatus( 'host_sql_audit', $actor, array( $sha, 'READ' ) ), "level of $actor is refused" );
  assert_eq( 201, astatus( 'host_sql_audit', null, array( $sha, 'READ' ) ), 'no sign-in' );
  assert_eq( array(), s6_audit( 'HOST_SQL' ), 'refusals wrote nothing' );

  assert_eq( 0, astatus( 'host_sql_audit', 106, array( $sha, 'READ' ) ) );
  assert_eq( 0, astatus( 'host_sql_audit', 106, array( $sha, 'WRITE' ) ) );
  assert_eq( 0, astatus( 'host_sql_audit', 106, array( $sha, 'REFUSED' ) ) );
  $rows = s6_audit( 'HOST_SQL' );
  assert_eq( 3, count( $rows ) );
  assert_eq( 106, (int) $rows[1]['actor_personID'] );
  assert_eq( $sha, $rows[1]['target_id'] );
  assert_eq( 'host_sql', $rows[1]['target_type'] );
  assert_eq( 'WRITE', json_decode( $rows[1]['new_values'], true )['kind'] );
  // The statement itself is never stored, only its hash
  assert_eq( false, strpos( json_encode( $rows ), 'SELECT 1' ) );

  assert_eq( 404, astatus( 'host_sql_audit', 106, array( 'nothex', 'READ' ) ), 'not a SHA-256 digest' );
  assert_eq( 404, astatus( 'host_sql_audit', 106, array( $sha, 'DROP' ) ), 'unknown kind' );
  assert_eq( 3, count( s6_audit( 'HOST_SQL' ) ), 'bad calls wrote nothing' );
}

function test_only_a_host_operator_writes_the_global_statistics_audit()
{
  access_reset();
  assert_eq( 201, astatus( 'host_stats_audit', 105, array( 'START', 'rebuild' ) ), 'level 4 is refused' );
  assert_eq( 201, astatus( 'host_stats_audit', 103, array( 'START', 'rebuild' ) ) );
  assert_eq( 0, astatus( 'host_stats_audit', 106, array( 'START', 'rebuild' ) ) );
  assert_eq( 0, astatus( 'host_stats_audit', 106, array( 'DONE', '' ) ) );
  assert_eq( 0, astatus( 'host_stats_audit', 106, array( 'REFUSED', 'another rebuild is running' ) ) );
  assert_eq( 404, astatus( 'host_stats_audit', 106, array( 'EXPLODE', '' ) ), 'unknown phase' );
  $rows = s6_audit( 'HOST_STATS' );
  assert_eq( 3, count( $rows ) );
  assert_eq( array( 'START', 'DONE', 'REFUSED' ), array_map( function ( $r ) { return json_decode( $r['new_values'], true )['phase']; }, $rows ) );
  assert_eq( 106, (int) $rows[0]['actor_personID'] );
}

function test_pam_grant_changes_are_audited_for_account_editors_only()
{
  access_reset();
  // Account administrators (0), superusers (4) and host operators (5) edit accounts
  foreach ( array( 101, 105, 106, 108 ) as $actor )
    assert_eq( 0, astatus( 'host_pam_audit', $actor, array( 'ADD', 'jdoe', 'granted' ) ), "editor $actor" );
  foreach ( array( 102, 103, 104, 107 ) as $actor )
    assert_eq( 201, astatus( 'host_pam_audit', $actor, array( 'ADD', 'jdoe', 'granted' ) ), "non-editor $actor" );
  assert_eq( 201, astatus( 'host_pam_audit', null, array( 'ADD', 'jdoe', 'granted' ) ) );
  assert_eq( 404, astatus( 'host_pam_audit', 105, array( 'ADD', "x'", 'granted' ) ), 'an unusable name is not audited as a grant target' );
  assert_eq( 404, astatus( 'host_pam_audit', 105, array( 'BURN', 'jdoe', '' ) ), 'unknown kind' );
  assert_eq( 0, astatus( 'host_pam_audit', 105, array( 'REFUSED', "x'; DROP USER 'a", 'name not allowed' ) ), 'a refusal names what was refused' );
  $rows = s6_audit( 'PAM_GRANT' );
  assert_eq( 5, count( $rows ) );
  assert_eq( 'pam_user', $rows[0]['target_type'] );
  assert_eq( 'jdoe', $rows[0]['target_id'] );
  assert_eq( 'ADD', json_decode( $rows[0]['new_values'], true )['kind'] );
  assert_eq( 'REFUSED', json_decode( $rows[4]['new_values'], true )['kind'] );
}

function test_the_new_host_routines_are_not_callable_without_a_sign_in_and_never_change_people()
{
  access_reset();
  $before = q1( connect( 'app' ), 'SELECT MD5( GROUP_CONCAT( CONCAT_WS( ",", personID, userlevel, userNamePAM ) ORDER BY personID ) ) FROM people' );
  astatus( 'host_sql_audit', 106, array( hash( 'sha256', 'x' ), 'READ' ) );
  astatus( 'host_pam_audit', 105, array( 'ADD', 'jdoe', '' ) );
  assert_eq( $before, q1( connect( 'app' ), 'SELECT MD5( GROUP_CONCAT( CONCAT_WS( ",", personID, userlevel, userNamePAM ) ORDER BY personID ) ) FROM people' ) );
}
