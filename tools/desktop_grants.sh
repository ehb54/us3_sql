#!/bin/bash
# Prints the grants that let desktop accounts call only the listed procedures.
# Usage: MYSQL="mysql -uroot -p..." tools/desktop_grants.sh <database> ['<desktop account>'@'<host>' ...]
#        MYSQL=... tools/desktop_grants.sh --check <database>
#
# Grants EXECUTE on each procedure in us3_desktop_routines.txt to the role us3_desktop and on each
# in us3_pam_routines.txt to the role us3_pam, then gives us3_desktop to each named account as its
# default role. PAM accounts get us3_pam from the instance setup.
#
# Loading a procedure with DROP PROCEDURE and CREATE PROCEDURE removes its grants, roles included, so
# run this after every load of the routines. It changes no table privilege: cutting an account down
# to the procedures is the site's cutover step (tools/desktop_cutover.sh).
#
# --check lists listed procedures the database does not have and exits 1 if there are any.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
MYSQL=${MYSQL:-mysql}
CHECK=0
if [ "${1:-}" = "--check" ]; then CHECK=1; shift; fi
DB=$1; shift

listed() { grep -v '^#' "$HERE/$1" | sed '/^$/d'; }
HAVE=$($MYSQL -N -B -e "SELECT ROUTINE_NAME FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = '$DB' AND ROUTINE_TYPE = 'PROCEDURE'")
MISSING=$(LC_ALL=C comm -23 <( { listed us3_desktop_routines.txt; listed us3_pam_routines.txt; } | LC_ALL=C sort -u ) <(echo "$HAVE" | LC_ALL=C sort -u))

if [ $CHECK = 1 ]; then
  if [ -n "$MISSING" ]; then echo "listed but not in $DB:"; echo "$MISSING"; exit 1; fi
  exit 0
fi
if [ -n "$MISSING" ]; then
  echo "desktop_grants.sh: listed procedures missing from $DB:" $MISSING >&2
  exit 1
fi

echo "CREATE ROLE IF NOT EXISTS us3_desktop;"
echo "CREATE ROLE IF NOT EXISTS us3_pam;"
for r in $(listed us3_desktop_routines.txt); do
  echo "GRANT EXECUTE ON PROCEDURE \`$DB\`.\`$r\` TO us3_desktop;"
done
for r in $(listed us3_pam_routines.txt); do
  echo "GRANT EXECUTE ON PROCEDURE \`$DB\`.\`$r\` TO us3_pam;"
done
for a in "$@"; do
  echo "GRANT us3_desktop TO $a;"
  echo "SET DEFAULT ROLE us3_desktop FOR $a;"
done
