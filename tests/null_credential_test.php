<?php
// A NULL credential is refused like a wrong password, for check_user, check_user_password, check_user_email,
// verify_user and the public procedures that call them. Run: php tests/run.php null_credential

function nc_call( $db, $proc, $guid, $credential, $args = array() )
{
  $all = array_merge( array( $guid, $credential ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

// The status a function returns and the person it leaves signed in on this connection
function nc_function( $db, $function, $who, $credential )
{
  list( $guid ) = person( $who );
  $arg = $function === 'check_user_email' ? "'$who@example.org'" : "'$guid'";
  $status = (int) q1( $db, "SELECT $function( $arg, " . sql_literal( $db, $credential ) . " ) AS status" );
  $row    = q( $db, 'SELECT @US3_ID AS id, @personGUID AS guid' )[0];
  return array( $status, $row['id'], $row['guid'] );
}

function test_null_credential_is_refused_by_the_check_functions()
{
  $db = connect();
  foreach ( array( 'analyst', 'admin' ) as $who )
  {
    list( , $pw ) = person( $who );
    foreach ( array( 'check_user', 'check_user_password', 'check_user_email', 'verify_user' ) as $f )
    {
      list( $ok, $id )   = nc_function( $db, $f, $who, $pw );
      assert_eq( config_code( 'OK' ), $ok, "$f $who with the password" );
      assert_true( $id !== null, "$f $who with the password signs the person in" );

      list( $bad, $badid ) = nc_function( $db, $f, $who, 'wrong-pw' );
      assert_true( $bad !== config_code( 'OK' ), "$f $who with a wrong password is refused" );
      assert_eq( null, $badid, "$f $who wrong password leaves nobody signed in" );

      list( $empty ) = nc_function( $db, $f, $who, '' );
      assert_true( $empty !== config_code( 'OK' ), "$f $who with an empty credential is refused" );

      list( $null, $nullid, $nullguid ) = nc_function( $db, $f, $who, null );
      assert_true( $null !== config_code( 'OK' ), "$f $who with a NULL credential is refused (status $null)" );
      assert_eq( $bad, $null, "$f $who NULL gets the wrong-password status" );
      assert_eq( null, $nullid, "$f $who NULL leaves no @US3_ID" );
      assert_eq( null, $nullguid, "$f $who NULL leaves no @personGUID" );
    }
  }
}

function test_null_credential_is_refused_by_public_procedures()
{
  $db = connect();
  list( $guid, $pw ) = person( 'analyst' );

  // Reads and a person lookup that verify the caller
  foreach ( array( array( 'get_buffer_component_info', array( 1 ) ), array( 'get_aprofile_desc', array() ), array( 'get_people', array( 'x' ) ) ) as $c )
  {
    list( $proc, $args ) = $c;
    $bad  = nc_call( $db, $proc, $guid, 'wrong-pw', $args );
    $null = nc_call( $db, $proc, $guid, null, $args );
    assert_true( (int) $null[0][0]['status'] !== config_code( 'OK' ), "$proc with a NULL credential is refused" );
    assert_eq( (int) $bad[0][0]['status'], (int) $null[0][0]['status'], "$proc NULL gets the wrong-password status" );
    assert_eq( count( $bad ), count( $null ), "$proc NULL returns no more than a wrong password does" );
  }

  // A solution save: with the password the call is judged on its content, with NULL it is not permitted
  $body = json_encode( array() );
  $save = function ( $credential ) use ( $db, $guid, $body ) {
    return nc_call( $db, 'save_solution', $guid, $credential, array( 1, uuid(), null, $body ) )[0][0]['outcome'];
  };
  assert_true( $save( 'analyst-pw' ) !== 'NOT_PERMITTED', 'the password gets as far as the payload check' );
  assert_eq( 'NOT_PERMITTED', $save( 'wrong-pw' ), 'a wrong password' );
  assert_eq( 'NOT_PERMITTED', $save( null ), 'a NULL credential' );

  // A NULL credential starts no session
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $before = (int) q1( $root, 'SELECT COUNT(*) FROM authSession' );
  $token  = bin2hex( random_bytes( 32 ) );
  $r = nc_call( $db, 'create_session', $guid, null, array( $token, 600 ) );
  assert_true( (int) $r[0][0]['status'] !== config_code( 'OK' ), 'create_session with a NULL credential is refused' );
  assert_eq( $before, (int) q1( $root, 'SELECT COUNT(*) FROM authSession' ), 'a NULL credential creates no session row' );

  // The password still starts one, and the token it makes still authenticates and a NULL beside it does not
  $r = nc_call( $db, 'create_session', $guid, 'analyst-pw', array( $token, 600 ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'create_session with the password' );
  list( $ok ) = nc_function( $db, 'check_user', 'analyst', $token );
  assert_eq( config_code( 'OK' ), $ok, 'a live session token still authenticates' );
  list( $nulltoken ) = nc_function( $db, 'check_user', 'analyst', null );
  assert_true( $nulltoken !== config_code( 'OK' ), 'a NULL credential beside a live session is refused' );
  $root->query( "DELETE FROM authSession WHERE tokenHash = SHA2( '$token', 256 )" );
  $root->close();
}

function test_null_credential_leaves_pam_people_unchanged()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  list( $guid ) = person( 'analyst2' );
  $root->query( "UPDATE people SET authenticatePAM = 1 WHERE personGUID = '$guid'" );
  $db = connect();
  try
  {
    // A PAM person is not checked against the stored password at all, so these two agree before and after
    list( $with ) = nc_function( $db, 'check_user_password', 'analyst2', 'anything' );
    list( $null ) = nc_function( $db, 'check_user_password', 'analyst2', null );
    assert_eq( $with, $null, 'a PAM person gets the same status for NULL as for any other credential' );
  }
  finally
  {
    $root->query( "UPDATE people SET authenticatePAM = 0 WHERE personGUID = '$guid'" );
    $root->close();
  }
}

// A person whose authenticatePAM is NULL is not a PAM person, so the stored password is still checked
function test_null_pam_flag_does_not_skip_the_password_check()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  list( $guid, $pw ) = person( 'analyst2' );
  $root->query( "UPDATE people SET authenticatePAM = NULL WHERE personGUID = '$guid'" );
  $db = connect();
  try
  {
    foreach ( array( 'check_user_password', 'check_user_email' ) as $f )
    {
      list( $ok )  = nc_function( $db, $f, 'analyst2', $pw );
      assert_eq( config_code( 'OK' ), $ok, "$f with the right password and a NULL PAM flag" );
      list( $bad, $badid ) = nc_function( $db, $f, 'analyst2', 'wrong-pw' );
      assert_true( $bad !== config_code( 'OK' ), "$f with a wrong password and a NULL PAM flag is refused (status $bad)" );
      assert_eq( null, $badid, "$f wrong password and a NULL PAM flag signs nobody in" );
    }
  }
  finally
  {
    $root->query( "UPDATE people SET authenticatePAM = 0 WHERE personGUID = '$guid'" );
    $root->close();
  }
}
