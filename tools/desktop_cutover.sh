#!/bin/bash
# Prints the per-site cutover that leaves a desktop account only the listed procedures.
# Usage: MYSQL="mysql -uroot -p..." tools/desktop_cutover.sh <database> '<desktop account>'@'<host>'
#
# Run it once every desktop that uses the instance is on 4.3: 4.2 desktops that sign in to a
# network (PAM) account as themselves stop working, and the PAM name-only check is refused.
# The account keeps its password but loses its table privileges, takes the us3_desktop role, must
# connect over TLS, and the instance is marked procedure-only, which server_capabilities reports.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DB=$1
ACCT=$2
"$HERE/desktop_grants.sh" "$DB" "$ACCT"
echo "REVOKE ALL PRIVILEGES ON \`$DB\`.* FROM $ACCT;"
echo "ALTER USER $ACCT REQUIRE SSL;"
echo "INSERT INTO \`$DB\`.authSetting ( name, value ) VALUES ( 'procedure_only', '1' ) ON DUPLICATE KEY UPDATE value = '1';"
