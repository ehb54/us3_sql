<?php
// Sign-in session tokens: issuance, use, expiry, revocation and grants.
// Run with: php tests/run.php tok_

function tok_hex() { return bin2hex( random_bytes( 32 ) ); }

function tok_login( $name )
{
  $logins = array( 'issuer'   => array( 'us3t_tok_issuer',   'tok-issuer-pw' ),
                   'consumer' => array( 'us3t_tok_consumer', 'tok-consumer-pw' ) );
  list( $u, $p ) = $logins[ $name ];
  return array( $u, $p );
}

// Registers an issuer account that may execute the session procedures, and a consumer account that may
// use a token and renew or end it but not make one.
function tok_setup()
{
  static $done = false;
  if ( $done )
    return;
  $name = cfg( 'db' );
  $root = connect( 'root' );
  foreach ( array( 'issuer', 'consumer' ) as $w )
  {
    list( $u, $p ) = tok_login( $w );
    $root->query( "CREATE USER IF NOT EXISTS '$u'@'%' IDENTIFIED BY '$p'" );
  }
  $root->query( "GRANT EXECUTE ON `$name`.* TO 'us3t_tok_issuer'@'%'" );
  foreach ( array( 'get_user_info', 'renew_session', 'end_session', 'confirm_password' ) as $r )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.$r TO 'us3t_tok_consumer'@'%'" );
  $root->select_db( $name );
  $root->query( "INSERT IGNORE INTO authSessionIssuer ( dbUser ) VALUES ( 'us3t_tok_issuer' )" );
  // a disabled person, an inactive one, and a level 0 administrator-style account
  foreach ( array( array( 20, 'disabled', 2, 1, 0 ), array( 21, 'inactive', 2, 0, 1 ), array( 22, 'level0', 0, 1, 1 ) ) as $p )
  {
    list( $id, $n, $lvl, $act, $en ) = $p;
    $root->query( "INSERT IGNORE INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                               account_enabled, userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( $id, '00000000-0000-4000-8000-0000000000$id', '$n', 'Test', '$n@example.org',
                            MD5( 'x' ), $act, $en, $lvl, 'NONE', '$n' )" );
  }
  $root->close();
  $done = true;
}

function tok_conn( $who )
{
  tok_setup();
  list( $u, $p ) = tok_login( $who );
  return new mysqli( cfg( 'host' ), $u, $p, cfg( 'db' ), cfg( 'port' ) );
}

function tok_guid( $who ) { return person( $who )[0]; }

function tok_issue( $guid, $token, $idle = 600, $method = 'lims' )
{
  $db   = tok_conn( 'issuer' );
  $sets = multi( $db, "CALL create_session_for( '$guid', '$token', '$method', $idle )" );
  return (int) $sets[0][0]['status'];
}

// The person the database sees for this token, or null when it is refused.
function tok_use( $guid, $token, $conn = null )
{
  $db   = $conn ?: tok_conn( 'consumer' );
  $sets = multi( $db, "CALL get_user_info( '$guid', '$token' )" );
  if ( ! $sets || (int) $sets[0][0]['status'] !== 0 )
    return null;
  return $sets;
}

function tok_root_exec( $sql )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( $sql );
  $n = $root->affected_rows;
  $root->close();
  return $n;
}

function test_tok_issue_use_and_store_only_the_digest()
{
  $t = tok_hex();
  assert_eq( 0, tok_issue( tok_guid( 'analyst' ), $t ), 'issuer creates a session' );
  assert_true( tok_use( tok_guid( 'analyst' ), $t ) !== null, 'the token authenticates its person' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  assert_eq( hash( 'sha256', $t ), q1( $root, "SELECT tokenHash FROM authSession WHERE tokenHash = '" . hash( 'sha256', $t ) . "'" ), 'the digest is stored' );
  assert_eq( null, q1( $root, "SELECT tokenHash FROM authSession WHERE tokenHash = '$t'" ), 'the token itself is not' );
}

function test_tok_wrong_person_and_malformed_tokens_are_refused()
{
  $t = tok_hex();
  tok_issue( tok_guid( 'analyst' ), $t );
  assert_eq( null, tok_use( tok_guid( 'analyst2' ), $t ), 'another person cannot use the token' );
  assert_eq( null, tok_use( tok_guid( 'analyst' ), tok_hex() ), 'an unknown token is refused' );
  assert_eq( 201, tok_issue( tok_guid( 'analyst' ), strtoupper( tok_hex() ) ), 'upper-case hex is refused' );
  assert_eq( 201, tok_issue( tok_guid( 'analyst' ), 'abc' ), 'a short token is refused' );
}

function test_tok_only_a_registered_issuer_can_make_a_session_for_a_person()
{
  $t  = tok_hex();
  $db = connect( 'app' );   // ALL privileges, not registered
  $s  = multi( $db, "CALL create_session_for( '" . tok_guid( 'analyst' ) . "', '$t', 'lims', 600 )" );
  assert_eq( 201, (int) $s[0][0]['status'], 'a broad account that is not registered is refused' );
  $c = tok_conn( 'consumer' );
  $threw = false;
  try { multi( $c, "CALL create_session_for( '" . tok_guid( 'analyst' ) . "', '$t', 'lims', 600 )" ); }
  catch ( mysqli_sql_exception $e ) { $threw = true; }
  $err = $c->errno;
  assert_true( $threw || $err === 1370, 'the consumer account has no EXECUTE on create_session_for' );
  assert_eq( null, tok_use( tok_guid( 'analyst' ), $t ), 'no session was made' );
}

function test_tok_issuer_identity_is_the_authenticated_account_not_a_session_variable()
{
  $t  = tok_hex();
  $db = tok_conn( 'issuer' );
  $db->query( "SET @USERNAME = 'someone'" );
  $db->query( "SET @US3_ID = 4" );
  assert_eq( 0, (int) multi( $db, "CALL create_session_for( '" . tok_guid( 'analyst' ) . "', '$t', 'lims', 600 )" )[0][0]['status'], 'registered account still works' );
  $app = connect( 'app' );
  $app->query( "INSERT INTO authSessionIssuer VALUES ( 'forged' )" );   // a table row alone is not an identity
  $t2 = tok_hex();
  $app->query( "SET @USERNAME = 'forged'" );
  assert_eq( 201, (int) multi( $app, "CALL create_session_for( '" . tok_guid( 'analyst' ) . "', '$t2', 'lims', 600 )" )[0][0]['status'], 'setting @USERNAME does not make an issuer' );
  tok_root_exec( "DELETE FROM authSessionIssuer WHERE dbUser = 'forged'" );
}

function test_tok_ineligible_people_get_no_session()
{
  foreach ( array( 20 => 'disabled', 21 => 'inactive', 22 => 'level 0' ) as $id => $why )
  {
    $t = tok_hex();
    assert_eq( 201, tok_issue( "00000000-0000-4000-8000-0000000000$id", $t ), "$why: issuance refused" );
    assert_eq( null, tok_use( "00000000-0000-4000-8000-0000000000$id", $t ), "$why: no session to use" );
  }
  assert_eq( 201, tok_issue( '00000000-0000-4000-8000-0000000000ff', tok_hex() ), 'an unknown person is refused' );
}

function test_tok_disabling_an_account_ends_an_existing_session()
{
  $t = tok_hex();
  tok_issue( tok_guid( 'analyst2' ), $t );
  assert_true( tok_use( tok_guid( 'analyst2' ), $t ) !== null, 'works first' );
  tok_root_exec( "UPDATE people SET account_enabled = 0 WHERE personID = 3" );
  assert_eq( null, tok_use( tok_guid( 'analyst2' ), $t ), 'refused once the account is disabled' );
  tok_root_exec( "UPDATE people SET account_enabled = 1 WHERE personID = 3" );
  assert_eq( null, tok_use( tok_guid( 'analyst2' ), $t ), 'enabling it again does not bring the session back' );

  // Eligibility is also checked on use, without relying on the trigger
  $t2 = tok_hex();
  tok_issue( tok_guid( 'analyst2' ), $t2 );
  tok_root_exec( "DROP TRIGGER people_ends_sessions_on_update" );
  tok_root_exec( "UPDATE people SET userlevel = 0 WHERE personID = 3" );
  assert_eq( null, tok_use( tok_guid( 'analyst2' ), $t2 ), 'level 0 is refused on use' );
  tok_root_exec( "UPDATE people SET userlevel = 2 WHERE personID = 3" );
  mysql_cli( cfg( 'db' ), cfg( 'sqldir' ) . '/us3_sessions.sql' );   // puts the trigger back
}

function test_tok_a_changed_password_ends_the_session()
{
  $t = tok_hex();
  tok_issue( tok_guid( 'analyst2' ), $t );
  tok_root_exec( "UPDATE people SET password = MD5( 'analyst2-pw2' ) WHERE personID = 3" );
  assert_eq( null, tok_use( tok_guid( 'analyst2' ), $t ), 'refused after the password changed' );
  tok_root_exec( "UPDATE people SET password = MD5( 'analyst2-pw' ) WHERE personID = 3" );
}

function test_tok_idle_and_hard_expiry_use_the_server_clock()
{
  $g = tok_guid( 'analyst' );
  $t = tok_hex();
  tok_issue( $g, $t, 600 );
  $c = tok_conn( 'consumer' );
  // The client clock moved a month back, or the zone moved a day forward, does not revive an expired session
  tok_root_exec( "UPDATE authSession SET expires = SYSDATE() - INTERVAL 1 DAY WHERE tokenHash = SHA2( '$t', 256 )" );
  $c->query( 'SET timestamp = ' . ( time() - 86400 * 30 ) );
  $c->query( "SET time_zone = '-12:00'" );
  assert_eq( null, tok_use( $g, $t, $c ), 'idle-expired session stays expired with a client clock moved back' );
  $c->query( "SET time_zone = '+13:00'" );
  $c->query( 'SET timestamp = ' . ( time() + 86400 * 30 ) );
  assert_eq( null, tok_use( $g, $t, $c ), 'and with a client clock moved forward' );

  $t2 = tok_hex();
  tok_issue( $g, $t2, 600 );
  tok_root_exec( "UPDATE authSession SET hardExpires = SYSDATE() - INTERVAL 1 DAY WHERE tokenHash = SHA2( '$t2', 256 )" );
  $c2 = tok_conn( 'consumer' );
  $c2->query( 'SET timestamp = ' . ( time() - 86400 * 30 ) );
  assert_eq( null, tok_use( $g, $t2, $c2 ), 'hard-expired session is refused' );

  // A live session is not shortened by a client clock moved forward or back
  $t3 = tok_hex();
  tok_issue( $g, $t3, 600 );
  $c3 = tok_conn( 'consumer' );
  $c3->query( 'SET timestamp = ' . ( time() + 86400 * 30 ) );
  assert_true( tok_use( $g, $t3, $c3 ) !== null, 'a live session works whatever the client clock says' );
}

function test_tok_renewal_moves_idle_expiry_but_never_past_the_hard_limit()
{
  $g = tok_guid( 'analyst' );
  $t = tok_hex();
  tok_issue( $g, $t, 600 );
  tok_root_exec( "UPDATE authSession SET expires = SYSDATE() + INTERVAL 5 SECOND WHERE tokenHash = SHA2( '$t', 256 )" );
  $db = tok_conn( 'consumer' );
  assert_eq( 0, (int) multi( $db, "CALL renew_session( '$g', '$t' )" )[0][0]['status'], 'renew works' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $left = (int) q1( $root, "SELECT TIMESTAMPDIFF( SECOND, SYSDATE(), expires ) FROM authSession WHERE tokenHash = SHA2( '$t', 256 )" );
  assert_true( $left > 500, "idle expiry moved forward ($left s)" );
  tok_root_exec( "UPDATE authSession SET hardExpires = SYSDATE() + INTERVAL 30 SECOND WHERE tokenHash = SHA2( '$t', 256 )" );
  multi( $db, "CALL renew_session( '$g', '$t' )" );
  $left = (int) q1( $root, "SELECT TIMESTAMPDIFF( SECOND, SYSDATE(), expires ) FROM authSession WHERE tokenHash = SHA2( '$t', 256 )" );
  assert_true( $left <= 30, "renewal stops at the hard limit ($left s)" );
}

function test_tok_end_session_revokes_and_a_token_cannot_make_a_token()
{
  $g = tok_guid( 'analyst' );
  $t = tok_hex();
  tok_issue( $g, $t );
  $db = tok_conn( 'consumer' );
  assert_eq( 0, (int) multi( $db, "CALL end_session( '$g', '$t' )" )[0][0]['status'], 'end_session' );
  assert_eq( null, tok_use( $g, $t ), 'revoked token is refused' );

  $t2 = tok_hex();
  tok_issue( $g, $t2 );
  $app = connect( 'app' );
  $s   = multi( $app, "CALL create_session( '$g', '$t2', '" . tok_hex() . "', 600 )" );
  assert_true( (int) $s[0][0]['status'] !== 0, 'create_session takes the password, not a token' );
}

function test_tok_a_token_does_not_confirm_a_signature()
{
  $g = tok_guid( 'analyst' );
  $t = tok_hex();
  tok_issue( $g, $t );
  $db = tok_conn( 'consumer' );
  $s  = multi( $db, "CALL confirm_password( '$g', '$t', '$t' )" );
  assert_true( (int) $s[0][0]['status'] !== 0, 'the token cannot stand in for the typed password' );
  $s = multi( $db, "CALL confirm_password( '$g', '$t', 'analyst-pw' )" );
  assert_eq( 0, (int) $s[0][0]['status'], 'the typed password confirms, with a live session' );
}

// ---- update_person on a fresh connection (self edit and administrator edit), with a password and a token ----

function tok_edit( $conn, $as, $secret, $id, $newpw )
{
  $g = tok_guid( $as );
  // An administrator may change another person's contact fields but not the email, so keep the stored one
  $email = $as === 'admin' ? tok_person_row( $id )['email'] : "e$id@example.org";
  $s = multi( $conn, "CALL update_person( '$g', '$secret', $id, 'F', 'L', 'a', 'c', 'ST', '1', '2', '$email', 'o', '$newpw' )" );
  return (int) $s[0][0]['status'];
}

function tok_person_row( $id )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $r = q( $root, "SELECT password, activated, account_enabled, authenticatePAM, lastLogin, email FROM people WHERE personID = $id" )[0];
  $root->close();
  return $r;
}

function test_tok_update_person_self_edit_sets_the_password_and_an_admin_edit_keeps_it()
{
  tok_root_exec( "UPDATE people SET authenticatePAM = 0, activated = 1, account_enabled = 1, password = MD5( 'analyst-pw' ), lastLogin = '2020-01-01 00:00:00' WHERE personID = 2" );
  // Administrator edits Alice on a fresh connection: password, activation and last login stay
  $before = tok_person_row( 2 );
  assert_eq( 0, tok_edit( connect( 'app' ), 'admin', person( 'admin' )[1], 2, 'changed-by-admin' ), 'admin edit' );
  $after = tok_person_row( 2 );
  assert_eq( $before['password'], $after['password'], 'admin edit keeps the target password' );
  assert_eq( $before['lastLogin'], $after['lastLogin'], 'admin edit keeps the target last login' );
  assert_eq( 1, (int) $after['account_enabled'], 'account state kept' );
  // Alice edits herself on a fresh connection: the password is hers to change
  assert_eq( 0, tok_edit( connect( 'app' ), 'analyst', 'analyst-pw', 2, 'self-chosen' ), 'self edit' );
  assert_eq( md5( 'self-chosen' ), tok_person_row( 2 )['password'], 'self edit sets the password' );
  tok_root_exec( "UPDATE people SET password = MD5( 'analyst-pw' ) WHERE personID = 2" );
}

function test_tok_update_person_self_edit_records_the_login_and_keeps_the_password_on_an_empty_new_one()
{
  tok_root_exec( "UPDATE people SET authenticatePAM = 0, activated = 1, account_enabled = 1, password = MD5( 'analyst-pw' ), lastLogin = '2020-01-01 00:00:00' WHERE personID = 2" );
  assert_eq( 0, tok_edit( connect( 'app' ), 'analyst', 'analyst-pw', 2, '' ), 'self edit with an empty new password' );
  $r = tok_person_row( 2 );
  assert_eq( md5( 'analyst-pw' ), $r['password'], 'an empty new password keeps the stored one' );
  assert_true( $r['lastLogin'] > '2021-01-01 00:00:00', 'the self edit records the login time' );
}

function test_tok_update_person_keeps_a_pam_accounts_password_and_state()
{
  tok_root_exec( "UPDATE people SET authenticatePAM = 1, password = '__invalid__', activated = 1, account_enabled = 1 WHERE personID = 3" );
  // The token is how the PAM person proves who they are on this connection
  $t = tok_hex();
  tok_issue( tok_guid( 'analyst2' ), $t, 600, 'pam' );
  assert_eq( 0, tok_edit( connect( 'app' ), 'analyst2', $t, 3, 'ignored' ), 'PAM self edit through a token' );
  $r = tok_person_row( 3 );
  assert_eq( '__invalid__', $r['password'], 'PAM self edit keeps the unusable password' );
  assert_eq( 1, (int) $r['account_enabled'], 'account still enabled' );
  assert_eq( 0, tok_edit( connect( 'app' ), 'admin', person( 'admin' )[1], 3, 'ignored' ), 'admin edit of a PAM person' );
  assert_eq( '__invalid__', tok_person_row( 3 )['password'], 'admin edit keeps it too' );
  tok_root_exec( "UPDATE people SET authenticatePAM = 0, password = MD5( 'analyst2-pw' ) WHERE personID = 3" );
}

function test_tok_an_analyst_cannot_edit_another_person()
{
  $before = tok_person_row( 3 );
  assert_true( tok_edit( connect( 'app' ), 'analyst', 'analyst-pw', 3, 'x' ) !== 0, 'refused' );
  assert_eq( $before, tok_person_row( 3 ), 'nothing changed' );
}
