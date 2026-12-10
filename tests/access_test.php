<?php
// Access administration: the entitlement, flat groups, policy revisions and the owner's shares, all
// through definer procedures that take a verified sign-in token. Builds on the account fixture
// (accounts 101..108: level 0,1,2,3,4,5,9,0).

function access_reset()
{
  acct_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 'protocol_run_grant', 'run_delegation', 'component_reuse_grant', 'access_accepted_run', 'access_group_member', 'access_group',
                   'access_policy_override', 'access_policy_revision', 'access_entitlement', 'access_audit' ) as $t )
    $root->query( "DELETE FROM $t" );
  $root->close();
}

function access_entitle( $from = -1, $until = 30 )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $from  = (int) $from;
  $until = (int) $until;
  $root->query( "REPLACE INTO access_entitlement VALUES ( 1, us3_utc_now() + INTERVAL $from DAY, us3_utc_now() + INTERVAL $until DAY, REPEAT( 'a', 64 ), NULL, us3_utc_now() )" );
  $root->close();
}

function acall( $proc, $actor, $args = array() )
{
  $db = connect( 'app' );
  $all = array_merge( array( $actor === null ? 'x' : token_for( $actor ) ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
  return multi( $db, $sql );
}

function astatus( $proc, $actor, $args = array() )
{
  return (int) acall( $proc, $actor, $args )[0][0]['status'];
}

function access_audit_actions()
{
  return array_column( q( connect( 'app' ), 'SELECT action FROM access_audit ORDER BY auditID' ), 'action' );
}

function access_protocol( $owner, $id = 9001 )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "DELETE FROM protocolPerson WHERE protocolID = $id" );
  $root->query( "DELETE FROM protocol WHERE protocolID = $id" );
  $root->query( "SET FOREIGN_KEY_CHECKS = 0" );
  $root->query( "INSERT INTO protocol ( protocolID, protocolGUID, description, xml, optimaHost ) VALUES ( $id, UUID(), 'proto-$id', '<x/>', 'h' )" );
  $root->query( "INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( $id, $owner )" );
  $root->query( "SET FOREIGN_KEY_CHECKS = 1" );
  $root->close();
  return $id;
}

function access_valid()
{
  return (int) q1( connect( 'app' ), 'SELECT us3_access_valid()' );
}

function test_only_a_superuser_publishes_the_entitlement_and_expiry_ends_it()
{
  access_reset();
  assert_eq( 0, access_valid(), 'no entitlement row means not valid' );
  $f = date( 'Y-m-d H:i:s', time() - 86400 );
  $u = date( 'Y-m-d H:i:s', time() + 86400 );
  $d = str_repeat( 'b', 64 );
  foreach ( array( 101, 103, 104 ) as $who )
    assert_true( astatus( 'access_entitlement_publish', $who, array( $f, $u, $d ) ) !== 0, "level of $who cannot publish" );
  assert_true( astatus( 'access_entitlement_publish', null, array( $f, $u, $d ) ) !== 0, 'a bad token cannot publish' );
  assert_eq( 0, astatus( 'access_entitlement_publish', 105, array( $f, $u, $d ) ), 'a superuser publishes' );
  assert_eq( 1, access_valid(), 'valid inside the window' );
  assert_true( astatus( 'access_entitlement_publish', 105, array( $u, $f, $d ) ) !== 0, 'an inverted window is refused' );
  assert_eq( 1, access_valid(), 'and changes nothing' );
  assert_eq( 0, astatus( 'access_entitlement_publish', 106, array( $f, date( 'Y-m-d H:i:s', time() - 60 ), $d ) ), 'a host operator renews with a past end' );
  assert_eq( 0, access_valid(), 'past the end the entitlement no longer applies' );
  assert_eq( array( 'ENTITLEMENT_PUBLISH', 'ENTITLEMENT_PUBLISH' ), access_audit_actions(), 'each publish is audited' );
}

function test_the_database_clock_cannot_be_moved_back_to_extend_the_entitlement()
{
  access_reset();
  access_entitle( -2, -1 );
  $db = connect( 'app' );
  assert_eq( 0, (int) q1( $db, 'SELECT us3_access_valid()' ), 'expired' );
  $db->query( 'SET timestamp = ' . ( time() - 3 * 86400 ) );
  assert_eq( 0, (int) q1( $db, 'SELECT us3_access_valid()' ), 'a session clock set into the past does not revive it' );
  $db->query( 'SET timestamp = DEFAULT' );
}

function test_the_runtime_account_cannot_write_access_tables_directly()
{
  access_reset();
  $rt = runtime_db();
  foreach ( array( 'access_entitlement', 'access_group', 'access_group_member', 'access_policy_override', 'access_policy_revision',
                   'access_policy_baseline', 'protocol_run_grant', 'run_delegation', 'component_reuse_grant', 'access_audit' ) as $t )
  {
    assert_true( try_sql( $rt, "DELETE FROM $t" ) !== null, "no delete on $t" );
    assert_true( try_sql( $rt, "UPDATE $t SET revoked_at_utc = NULL" ) !== null || $t === 'x', "no update on $t" );
  }
}

function test_groups_are_managed_by_account_administrators_and_superusers_inside_an_entitlement()
{
  access_reset();
  $r = acall( 'access_group_create', 101, array( 'Core Lab', 'operators', 2 ) );
  assert_true( (int) $r[0][0]['status'] !== 0, 'no entitlement: refused' );
  access_entitle();
  foreach ( array( 102, 103, 104 ) as $who )
    assert_true( astatus( 'access_group_create', $who, array( "G$who", '', 2 ) ) !== 0, "level of $who cannot create" );
  assert_true( astatus( 'access_group_create', 101, array( 'Too high', '', 4 ) ) !== 0, 'a group cannot carry level 4' );
  assert_true( astatus( 'access_group_create', 101, array( 'Floor', '', 0 ) ) !== 0, 'a group cannot carry level 0' );
  $r = acall( 'access_group_create', 101, array( 'Core Lab', 'operators', 2 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'an account administrator creates a group' );
  $gid = (int) $r[0][0]['groupID'];
  assert_true( astatus( 'access_group_create', 105, array( 'Core Lab', '', 2 ) ) !== 0, 'a duplicate name is refused' );
  assert_eq( 0, astatus( 'access_group_update', 105, array( $gid, 'Core Lab', 'edited', 3 ) ), 'a superuser edits it' );
  assert_eq( 0, astatus( 'access_group_delete', 105, array( $gid ) ), 'and deletes it' );
  assert_eq( array( 'GROUP_CREATE', 'GROUP_UPDATE', 'GROUP_DELETE' ), access_audit_actions(), 'each change is audited' );
}

function test_a_group_role_is_the_union_with_the_direct_role_and_ends_with_the_membership()
{
  access_reset();
  access_entitle();
  $g1 = (int) acall( 'access_group_create', 105, array( 'Operators', '', 2 ) )[0][0]['groupID'];
  $g2 = (int) acall( 'access_group_create', 105, array( 'Managers', '', 3 ) )[0][0]['groupID'];
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'no membership: stored level' );
  assert_eq( 0, astatus( 'access_group_member_add', 101, array( $g1, 102 ) ), 'level 0 adds a registered user' );
  assert_eq( 2, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'the group raises the working level' );
  assert_true( astatus( 'access_group_member_add', 101, array( $g1, 102 ) ) !== 0, 'a second add is a duplicate' );
  assert_eq( 0, astatus( 'access_group_member_add', 101, array( $g2, 102 ) ), 'a second group' );
  assert_eq( 3, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'union of both groups' );
  assert_eq( 0, astatus( 'access_group_member_remove', 101, array( $g2, 102 ) ), 'removing one source' );
  assert_eq( 2, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'leaves the other' );
  assert_eq( 0, astatus( 'access_group_member_remove', 101, array( $g1, 102 ) ), 'removing the last' );
  assert_eq( 1, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'back to the stored level' );
  // A group never changes level 0, 4 or above, or a person the actor may not manage
  assert_true( astatus( 'access_group_member_add', 101, array( $g1, 101 ) ) !== 0, 'an account administrator cannot be a member' );
  assert_true( astatus( 'access_group_member_add', 101, array( $g1, 105 ) ) !== 0, 'level 0 cannot add a superuser' );
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g1, 104 ) ), 'a superuser adds a data manager' );
  assert_eq( 3, (int) q1( $app, 'SELECT us3_effective_level( 104, 3 )' ), 'a group below the stored level changes nothing' );
}

function test_a_group_role_signs_a_registered_user_into_the_science_procedures_only_while_entitled()
{
  access_reset();
  access_entitle();
  $g = (int) acall( 'access_group_create', 105, array( 'Operators', '', 2 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'member added' );
  $app = connect( 'app' );
  $check = function () use ( $app ) { return (int) q1( $app, "SELECT check_user( '" . acct_guid( 102 ) . "', '" . acct_pw( 102 ) . "' )" ); };
  assert_eq( 0, $check(), 'the member passes the scientific floor through the group' );
  access_entitle( -3, -1 );
  assert_true( $check() !== 0, 'at expiry the stored level 1 applies again' );
  assert_eq( 1, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM access_group_member WHERE personID = 102' ), 'the membership is kept' );
  access_entitle();
  assert_eq( 0, $check(), 'renewal restores it' );
}

function test_the_account_administrator_floor_survives_a_group()
{
  access_reset();
  access_entitle();
  assert_eq( 0, (int) q1( connect( 'app' ), 'SELECT us3_effective_level( 101, 0 )' ), 'level 0 stays 0' );
}

function test_editable_cells_follow_the_baseline_until_an_override_is_published()
{
  access_reset();
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'baseline allows analyst' );
  assert_eq( 0, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 1 )" ), 'baseline: registered user holds nothing' );
  assert_true( q1( $app, "SELECT us3_policy_allows( 'nope.action', 2 )" ) === null, 'an unknown action is neither allow nor deny' );
  assert_true( astatus( 'access_policy_publish', 105, array( 'why', 'protocols.run_shared:2:0' ) ) !== 0, 'no entitlement: refused' );
  access_entitle();
  assert_true( astatus( 'access_policy_publish', 104, array( 'why', 'protocols.run_shared:2:0' ) ) !== 0, 'level 3 cannot publish' );
  assert_true( astatus( 'access_policy_publish', 105, array( '', 'protocols.run_shared:2:0' ) ) !== 0, 'a reason is required' );
  assert_true( astatus( 'access_policy_publish', 105, array( 'why', 'accounts.manage:0:0' ) ) !== 0, 'a fixed cell is refused' );
  assert_true( astatus( 'access_policy_publish', 105, array( 'why', 'protocols.run_shared:2:0,accounts.manage:0:0' ) ) !== 0, 'one bad item refuses the whole revision' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'and nothing was applied' );
  assert_eq( 0, astatus( 'access_policy_publish', 105, array( 'restrict analysts', 'protocols.run_shared:2:0' ) ), 'a valid revision publishes' );
  assert_eq( 0, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'the override applies' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 3 )" ), 'other levels are untouched' );
  access_entitle( -3, -1 );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'after expiry the baseline applies; the revision is kept' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM access_policy_override' ), 'nothing was deleted' );
  access_entitle();
  assert_eq( 0, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'renewal restores the override' );
  assert_eq( 0, astatus( 'access_policy_publish', 105, array( 'restore', '' ) ), 'publishing an empty set restores the baseline' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'cleared' );
  $acts = access_audit_actions();
  assert_eq( 2, count( array_keys( $acts, 'POLICY_PUBLISH' ) ), 'both revisions are audited with their reason' );
}

function test_the_effective_view_names_the_source_of_each_value()
{
  access_reset();
  access_entitle();
  acall( 'access_policy_publish', 105, array( 'restrict', 'components.reuse:2:0' ) );
  $res = acall( 'access_policy_effective', 104 );
  $rows = $res[1];
  $cell = null;
  foreach ( $rows as $r )
    if ( $r['action_key'] === 'components.reuse' && (int) $r['userlevel'] === 2 )
      $cell = $r;
  assert_true( $cell !== null && $cell['source'] === 'override' && (int) $cell['effective_allowed'] === 0, 'override shown with its source' );
  assert_true( astatus( 'access_policy_effective', 102 ) !== 0, 'a registered user cannot read the matrix' );
}

function test_a_protocol_run_grant_needs_the_owner_the_entitlement_and_the_policy()
{
  access_reset();
  $p = access_protocol( 103 );
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 104 ) ) !== 0, 'no entitlement: refused' );
  access_entitle();
  assert_true( astatus( 'access_run_grant_create', 104, array( $p, 103 ) ) !== 0, 'a non-owner cannot share' );
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 103 ) ) !== 0, 'not to themself' );
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 102 ) ) !== 0, 'a registered user holds no run right' );
  $r = acall( 'access_run_grant_create', 103, array( $p, 104 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'the owner shares with an eligible operator' );
  $gid = (int) $r[0][0]['grantID'];
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 104 ) ) !== 0, 'one active grant per recipient' );
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_run_shared( 104, $p )" ), 'the recipient may run' );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_run_shared( 105, $p )" ), 'a stranger may not' );
  access_entitle( -3, -1 );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_run_shared( 104, $p )" ), 'at expiry the grant stops authorizing new runs' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM protocol_run_grant WHERE revoked_at_utc IS NULL' ), 'the grant is kept' );
  assert_eq( 0, astatus( 'access_run_grant_revoke', 103, array( $gid ) ), 'the owner revokes even when expired' );
  access_entitle();
  assert_eq( 0, (int) q1( $app, "SELECT access_can_run_shared( 104, $p )" ), 'revoked stays revoked' );
  assert_true( astatus( 'access_run_grant_revoke', 103, array( $gid ) ) !== 0, 'a second revoke finds nothing' );
  assert_eq( array( 'RUN_GRANT', 'RUN_REVOKE' ), access_audit_actions(), 'audited' );
}

function test_a_policy_override_removes_the_right_to_share_or_run()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 103 );
  acall( 'access_policy_publish', 105, array( 'no analyst runs', 'protocols.run_shared:2:0' ) );
  assert_true( astatus( 'access_run_grant_create', 104, array( $p, 103 ) ) !== 0, 'non-owner anyway' );
  $p2 = access_protocol( 104, 9002 );
  assert_true( astatus( 'access_run_grant_create', 104, array( $p2, 103 ) ) !== 0, 'the recipient at level 2 cannot be granted a run right the policy removed' );
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p2, 105 ) ), 'a level it still allows can be' );
}

function test_delegation_is_the_investigators_own_scoped_and_revocable()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 103 );
  assert_true( astatus( 'access_delegation_create', 104, array( 103, $p, null ) ) !== 0, 'a non-owner cannot delegate' );
  assert_true( astatus( 'access_delegation_create', 103, array( 104, $p, date( 'Y-m-d H:i:s', time() - 60 ) ) ) !== 0, 'a past end is refused' );
  $r = acall( 'access_delegation_create', 103, array( 104, $p, date( 'Y-m-d H:i:s', time() + 3600 ) ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'the investigator delegates a protocol' );
  $d = (int) $r[0][0]['delegationID'];
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT access_delegation_active( 103, 104, $p )" ), 'active' );
  assert_eq( 0, (int) q1( $app, "SELECT access_delegation_active( 103, 105, $p )" ), 'only for that operator' );
  assert_true( astatus( 'access_delegation_revoke', 102, array( $d ) ) !== 0, 'a stranger cannot revoke' );
  assert_eq( 0, astatus( 'access_delegation_revoke', 103, array( $d ) ), 'the investigator revokes' );
  assert_eq( 0, (int) q1( $app, "SELECT access_delegation_active( 103, 104, $p )" ), 'and it stops' );
}

function test_component_reuse_follows_owner_public_and_active_grants()
{
  access_reset();
  access_entitle();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM bufferPerson WHERE bufferID = 9101' );
  $root->query( 'DELETE FROM buffer WHERE bufferID = 9101' );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 9101, UUID(), 'b' )" );
  $root->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 9101, 103, 1 )' );
  $root->close();
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_reuse( 103, 'buffer', 9101 )" ), 'the owner' );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'a private item is not reusable by another' );
  assert_true( astatus( 'access_component_grant_create', 104, array( 'buffer', 9101, 105 ) ) !== 0, 'a non-owner cannot grant' );
  $r = acall( 'access_component_grant_create', 103, array( 'buffer', 9101, 104 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'the owner grants reuse' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'the recipient reuses it' );
  access_entitle( -3, -1 );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'at expiry the grant stops authorizing' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_reuse( 103, 'buffer', 9101 )" ), 'the owner is unaffected' );
  access_entitle();
  assert_eq( 0, astatus( 'access_component_grant_revoke', 103, array( (int) $r[0][0]['grantID'] ) ), 'revoked' );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'and gone' );
}

function test_the_audit_is_read_by_superusers_and_lists_the_actor()
{
  access_reset();
  access_entitle();
  acall( 'access_group_create', 105, array( 'Operators', '', 2 ) );
  assert_true( astatus( 'access_audit_list', 104 ) !== 0, 'level 3 cannot read the audit' );
  $res = acall( 'access_audit_list', 105 );
  assert_eq( 0, (int) $res[0][0]['status'], 'a superuser reads it' );
  assert_eq( 105, (int) $res[1][0]['actor_personID'], 'with the actor' );
}

function test_a_shared_protocol_can_be_read_by_the_recipient_but_not_changed_or_deleted()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 104 );
  $app = connect( 'app' );
  $read = function ( $who ) use ( $app, $p ) {
    return multi( $app, "CALL get_protocol_info( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $p )" );
  };
  assert_true( (int) $read( 103 )[0][0]['status'] !== 0, 'before the grant the recipient cannot read it' );
  assert_eq( 0, (int) $read( 104 )[0][0]['status'], 'the owner can' );
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'granted' );
  $res = $read( 103 );
  assert_eq( 0, (int) $res[0][0]['status'], 'the recipient reads the saved settings' );
  assert_eq( 'proto-9001', $res[1][0]['description'], 'with the protocol content' );
  $del = multi( $app, "CALL delete_protocol( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', $p )" );
  assert_true( (int) $del[0][0]['status'] !== 0, 'the grant gives no right to delete' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM protocol WHERE protocolID = $p" ), 'the protocol is still there' );
  $list = multi( $app, "CALL get_shared_protocol_desc( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "' )" );
  assert_eq( 1, count( $list[1] ), 'it is listed as shared with the recipient' );
  assert_eq( 104, (int) $list[1][0]['ownerID'], 'with its owner' );
  $none = multi( $app, "CALL get_shared_protocol_desc( '" . acct_guid( 105 ) . "', '" . acct_pw( 105 ) . "' )" );
  assert_eq( 0, count( $none[1] ?? array() ), 'and not to anyone else' );
  access_entitle( -3, -1 );
  assert_true( (int) $read( 103 )[0][0]['status'] !== 0, 'at expiry the recipient can no longer read it' );
  assert_eq( 0, (int) $read( 104 )[0][0]['status'], 'the owner still can' );
}

function test_a_reuse_grant_lets_the_recipient_attach_a_private_buffer_to_their_solution()
{
  access_reset();
  access_entitle();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 'solutionBuffer', 'solutionPerson', 'solution', 'bufferPerson', 'buffer' ) as $t )
    $root->query( "DELETE FROM $t" . ( $t === 'buffer' ? ' WHERE bufferID = 9101' : '' ) );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 9101, UUID(), 'b' )" );
  $root->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 9101, 104, 1 )' );
  $root->query( "INSERT INTO solution ( solutionID, solutionGUID, description ) VALUES ( 9201, UUID(), 's' )" );
  $root->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 9201, 103 )' );
  $root->close();
  $app = connect( 'app' );
  $attach = function () use ( $app ) {
    return (int) multi( $app, "CALL new_solutionBuffer( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 9201, 9101, '' )" )[0][0]['status'];
  };
  assert_true( $attach() !== 0, 'a private buffer of another person cannot be attached' );
  assert_eq( 0, astatus( 'access_component_grant_create', 104, array( 'buffer', 9101, 103 ) ), 'the owner grants reuse' );
  assert_eq( 0, $attach(), 'now it can' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM solutionBuffer WHERE solutionID = 9201 AND bufferID = 9101' ), 'and is attached' );
  assert_eq( '104', q1( $app, 'SELECT personID FROM bufferPerson WHERE bufferID = 9101' ), 'the buffer keeps its owner' );
  access_entitle( -3, -1 );
  assert_true( $attach() !== 0, 'at expiry the grant stops authorizing a new attach' );
}

function accept_call( $who, $protocol, $investigator, $submission, $digest )
{
  $app = connect( 'app' );
  return multi( $app, "CALL access_run_accept( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $protocol, $investigator, '$submission', '$digest' )" )[0][0];
}

function test_a_run_is_accepted_for_its_owner_a_share_recipient_or_a_delegate_and_kept_as_evidence()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 104 );
  $d = hash( 'sha256', '<x/>' );
  assert_eq( 0, (int) accept_call( 104, $p, 104, 'own-1', $d )['status'], 'the owner runs for themself' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-1', $d )['status'] !== 0, 'a stranger is refused' );
  assert_true( (int) accept_call( 103, $p, 104, 'bob-2', $d )['status'] !== 0, 'and cannot run for the owner' );
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'shared with Bob' );
  $r = accept_call( 103, $p, 103, 'bob-3', $d );
  assert_eq( 0, (int) $r['status'], 'Bob runs for himself under the share' );
  assert_eq( $r['acceptID'], accept_call( 103, $p, 103, 'bob-3', $d )['acceptID'], 'a repeat returns the first result' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-3', str_repeat( 'c', 64 ) )['status'] !== 0, 'the same submission with another digest is refused' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-4', str_repeat( 'c', 64 ) )['status'] !== 0, 'a changed protocol (digest) is refused' );
  assert_true( (int) accept_call( 103, $p, 104, 'bob-5', $d )['status'] !== 0, 'a share is not a delegation' );
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'Alice delegates to Bob' );
  assert_eq( 0, (int) accept_call( 103, $p, 104, 'bob-6', $d )['status'], 'Bob runs for Alice under the delegation' );
  $app = connect( 'app' );
  assert_eq( array( 'owner', 'share', 'delegation' ), array_column( q( $app, 'SELECT basis FROM access_accepted_run ORDER BY acceptID' ), 'basis' ), 'each basis is recorded' );
  // Evidence outlives the share and the protocol
  access_entitle( -3, -1 );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE protocol SET xml = '<changed/>' WHERE protocolID = $p" );
  $root->close();
  $res = multi( $app, "CALL get_accepted_run_input( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', " . (int) $r['acceptID'] . " )" );
  assert_eq( 0, (int) $res[0][0]['status'], 'the accepting person still reads the accepted inputs' );
  assert_eq( '<x/>', $res[1][0]['protocol_xml'], 'as they were accepted' );
  $other = multi( $app, "CALL get_accepted_run_input( '" . acct_guid( 102 ) . "', '" . acct_pw( 102 ) . "', " . (int) $r['acceptID'] . " )" );
  assert_true( (int) $other[0][0]['status'] !== 0, 'a person with no part in the run does not' );
}

function test_the_entitlement_status_has_a_status_on_a_fresh_connection_and_a_missing_component_cannot_be_granted()
{
  access_reset();
  access_entitle();
  $res = multi( connect( 'app' ), 'CALL access_entitlement_status()' );
  assert_eq( 0, (int) $res[0][0]['status'], 'status is 0, not NULL' );
  assert_eq( 1, (int) $res[0][0]['valid'], 'valid' );
  assert_true( astatus( 'access_component_grant_create', 103, array( 'buffer', 987654, 104 ) ) !== 0, 'a component that does not exist is refused' );
  assert_eq( 0, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM component_reuse_grant' ), 'and no grant row is made' );
}

function test_the_institution_policy_decides_who_adds_buffer_components_among_levels_2_to_4()
{
  access_reset();
  access_entitle();
  $app = connect( 'app' );
  $add = function ( $who, $n ) use ( $app ) {
    return (int) multi( $app, "CALL create_buffer_component( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', UUID(), 'comp-$n', 'M', '0-1', 0, '1', '1' )" )[0][0]['status'];
  };
  assert_eq( 0, $add( 103, 1 ), 'an analyst adds a component by default' );
  assert_eq( 0, astatus( 'access_policy_publish', 105, array( 'no analyst components', 'buffer_components.create:2:0' ) ), 'policy removes it for analysts' );
  assert_true( $add( 103, 2 ) !== 0, 'an analyst is now refused' );
  assert_eq( 0, $add( 104, 3 ), 'a data manager still may' );
  assert_eq( 0, $add( 106, 4 ), 'a host operator is not governed by the editable cells' );
  access_entitle( -3, -1 );
  assert_eq( 0, $add( 103, 5 ), 'at expiry the baseline applies again' );
}
