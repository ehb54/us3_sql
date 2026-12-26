#!/bin/bash
# Prints the GRANT statements for the account the LIMS web pages use at run time.
# Usage: MYSQL="mysql -uroot -p..." tools/web_runtime_grants.sh <database> '<account>'@'<host>'
#
# The account may read and write every table of the instance database, except that it
#   - cannot insert, delete or change the authority columns of people (role, status, activation,
#     reviewer role, cluster authorizations, PAM identity, GUID) or the password: the account_* procedures do
#     that, after checking the signed-in person's authority;
#   - has no privilege on authSession or authSessionIssuer, which hold the sign-in tokens, on authPasswordFailure,
#     authSigningGrant or authSetting, which the sign-in procedures keep, or on the access tables, which the
#     access_* procedures write;
#   - can only read and add rows to people_audit and to autoflowGMPReportEsignHistory, never change or remove them;
#   - can read and add operation records and complete a record's receipt, but never change another column or
#     remove a record;
#   - can add collaborator rows to permits but not instrument rows (the account_update procedure does);
#   - can only read the Optima metadata, and has no privilege on the
#     published file content, which the authorized optima_artifact_* procedures serve.
# It holds no DDL privilege and no privilege on other databases. EXECUTE covers the procedures.
# The tables dbutils keeps for itself (_dbutils_*) are not the web pages' to touch.
# One statement per table, because a table cannot be left out of a schema-wide grant.
set -euo pipefail
DB=$1
ACCT=$2
MYSQL=${MYSQL:-mysql}
TABLES=$($MYSQL -N -B -e "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA = '$DB' AND TABLE_TYPE = 'BASE TABLE' AND LEFT(TABLE_NAME, 9) <> '_dbutils_' ORDER BY TABLE_NAME")
for t in $TABLES; do
  case "$t" in
    people)
      echo "GRANT SELECT ON \`$DB\`.\`people\` TO $ACCT;"
      echo "GRANT UPDATE (fname, lname, address, city, state, zip, country, phone, organization, email, lastLogin) ON \`$DB\`.\`people\` TO $ACCT;" ;;
    authSession|authSessionIssuer|authPasswordFailure|authSigningGrant|authSetting|access_*|protocol_run_grant|run_delegation|component_reuse_grant)
      ;;   # reached only through the account_session_*, account_* and access_* procedures
    people_audit|autoflowGMPReportEsignHistory)
      echo "GRANT SELECT, INSERT ON \`$DB\`.\`$t\` TO $ACCT;" ;;
    operationRecord)
      echo "GRANT SELECT, INSERT ON \`$DB\`.\`operationRecord\` TO $ACCT;"
      echo "GRANT UPDATE (receipt) ON \`$DB\`.\`operationRecord\` TO $ACCT;" ;;
    optimaArtifactChunk|optimaArtifactUpload)
      ;;   # reached only through the optima_artifact_* procedures
    optima*)
      echo "GRANT SELECT ON \`$DB\`.\`$t\` TO $ACCT;" ;;
    permits)
      echo "GRANT SELECT, DELETE ON \`$DB\`.\`permits\` TO $ACCT;"
      echo "GRANT INSERT (personID, collaboratorID) ON \`$DB\`.\`permits\` TO $ACCT;" ;;
    *)
      echo "GRANT SELECT, INSERT, UPDATE, DELETE ON \`$DB\`.\`$t\` TO $ACCT;" ;;
  esac
done
echo "GRANT EXECUTE, CREATE TEMPORARY TABLES ON \`$DB\`.* TO $ACCT;"
