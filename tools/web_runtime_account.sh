#!/bin/bash
# Prints the SQL that creates or refreshes the LIMS web account of one instance and grants it only what the
# web pages need (see web_runtime_grants.sh). The web account is '<dbuser>_web'; its password is the first 32
# hex digits of HMAC-SHA256( key = the instance account's password, message = "us3-web:<database>" ), so
# newinst, the upgrade tools and the Ansible roles all derive the same value and nothing stores a second secret.
# Usage: MYSQL="mysql -uroot -p..." tools/web_runtime_account.sh <database> <dbuser> <dbuser password | ->
#        (with -, the password is read from the environment variable US3_WEB_ACCOUNT_KEY, not the command line)
#        tools/web_runtime_account.sh --password <database> <dbuser password>   (prints only the password)
# The instance account (<dbuser>) keeps its own privileges: provisioning and the dbutils tools use it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

web_password() {   # database, key
  if command -v openssl >/dev/null 2>&1; then
    printf '%s' "us3-web:$1" | openssl dgst -sha256 -hmac "$2" | awk '{print $NF}' | cut -c1-32
  else
    US3_WEB_MSG="us3-web:$1" US3_WEB_KEY="$2" php -r 'echo substr( hash_hmac( "sha256", getenv( "US3_WEB_MSG" ), getenv( "US3_WEB_KEY" ) ), 0, 32 ), "\n";'
  fi
}

if [ "${1:-}" = "--password" ]; then
  web_password "$2" "$3"
  exit 0
fi

DB=$1
USER=$2
KEY=$3
if [ "$KEY" = "-" ]; then
  KEY=${US3_WEB_ACCOUNT_KEY:?US3_WEB_ACCOUNT_KEY is not set}
fi
WEB="${USER}_web"
PW=$(web_password "$DB" "$KEY")
for host in localhost '%'; do
  echo "CREATE USER IF NOT EXISTS '$WEB'@'$host' IDENTIFIED BY '$PW';"
  echo "ALTER USER '$WEB'@'$host' IDENTIFIED BY '$PW';"
  echo "REVOKE ALL PRIVILEGES, GRANT OPTION FROM '$WEB'@'$host';"
done
for host in localhost '%'; do
  "$here/web_runtime_grants.sh" "$DB" "'$WEB'@'$host'"
done
