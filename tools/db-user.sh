#!/usr/bin/env bash
# Create, reset or drop a personal Postgres role on a platform instance, as the
# master user, through the bastion. Run via the Makefile:
#
#   make db-user      NAME=alice DB=primary [MODE=readwrite|readonly] [DATABASES=all|appdb,eventos] [PASSWORD=keep]
#   make db-user-drop NAME=alice DB=primary
#
# DB names the instance. DATABASES names the databases on it the role may use:
# by default only the one the platform created (appdb on primary), "all" for
# every database on the instance, or a comma-separated list. Table and schema
# privileges live inside each database, so one added by hand (DBA.md, "More
# logical databases on the same instance") gives an existing role nothing until
# it is named here. Run this again with PASSWORD=keep to add a database without
# rotating the password.
#
# The master password is read from Secrets Manager into the environment of the
# psql process only; the new role's password is printed once and never stored.
set -euo pipefail

STACK="$1"; NAME="$2"; DB="$3"; MODE="${4:-readwrite}"; DATABASES="${5:-}"
TF="${TF:-terraform}"
PORT="${PORT:-25432}"   # off the 15432 range so it never collides with a teammate's tunnel on this machine

if ! [[ "$NAME" =~ ^[a-z_][a-z0-9_]{0,62}$ ]]; then
  echo "NAME must be a lowercase Postgres identifier: letters, digits, underscores."
  # qa-db derives the role from the Identity Center username with exactly this
  # substitution, so suggesting it here keeps both ends on the same name without
  # anyone having to remember the rule.
  SUGGEST=$(printf '%s' "$NAME" | tr 'A-Z' 'a-z' | tr '.-' '__')
  [[ "$SUGGEST" =~ ^[a-z_][a-z0-9_]{0,62}$ ]] && \
    echo "For the Identity Center user '$NAME', that is:  make db-user NAME=$SUGGEST DB=$DB"
  exit 1
fi
case "$MODE" in readwrite|readonly|drop) ;; *) echo "MODE must be readwrite, readonly or drop"; exit 1;; esac
command -v psql >/dev/null || { echo "psql is required: brew install libpq && brew link --force libpq"; exit 1; }
command -v session-manager-plugin >/dev/null || { echo "session-manager-plugin is required: brew install --cask session-manager-plugin"; exit 1; }

out() { "$TF" -chdir="$STACK" output -json "$1"; }
py()  { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }

REGION=$(out region | py 'print(d)')
INSTANCE=$(out bastion_instance_id | py 'print(d)')
DOC=$(out bastion_forward_commands | py "c=d['$DB']; print(c.split('--document-name ')[1].split()[0])")
DBNAME=$(out databases | py "print(d['$DB']['db_name'])")
ADMIN=$(out databases | py "print(d['$DB']['username'])")
SECRET=$(out databases | py "print(d['$DB']['secret_arn'])")

! lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1 || { echo "127.0.0.1:$PORT is in use; run again with PORT=<free port>"; exit 1; }

LOG=$(mktemp -t db-user)
aws ssm start-session --target "$INSTANCE" --region "$REGION" --document-name "$DOC" \
    --parameters "{\"localPortNumber\":[\"$PORT\"]}" >"$LOG" 2>&1 &
TUN=$!
trap 'kill $TUN 2>/dev/null || true; wait $TUN 2>/dev/null || true; rm -f "$LOG"' EXIT
for _ in $(seq 1 40); do
  grep -q "Waiting for connections" "$LOG" 2>/dev/null && break
  kill -0 "$TUN" 2>/dev/null || { cat "$LOG" >&2; echo "tunnel did not start"; exit 1; }
  sleep 0.5
done
grep -q "Waiting for connections" "$LOG" || { cat "$LOG" >&2; echo "tunnel did not come up"; exit 1; }

PGPASSWORD=$(aws secretsmanager get-secret-value --secret-id "$SECRET" --region "$REGION" \
    --query SecretString --output text | py 'print(d["password"])')
export PGPASSWORD
# $1 is the database to connect to. Schema and table privileges, and default
# privileges, only take effect in the database they are issued from, so most
# statements below run once per target database.
psql_() { local db="$1"; shift; psql "host=127.0.0.1 port=$PORT sslmode=require dbname=$db user=$ADMIN connect_timeout=15" -X -q -v ON_ERROR_STOP=1 "$@"; }

# Every database on the instance except the ones RDS and Postgres keep for
# themselves. This is what DATABASES=all means, and what drop has to sweep.
all_databases() {
  psql_ "$DBNAME" -Atc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname NOT IN ('rdsadmin', 'postgres') ORDER BY 1"
}

if [ "$MODE" = drop ]; then
  # Since PostgreSQL 16, REASSIGN OWNED and DROP OWNED need the privileges of
  # the role, and creating a role only gives its creator ADMIN OPTION on it.
  # Becoming a member is what ADMIN OPTION permits, and the role is about to
  # go, so nothing is kept.
  psql_ "$DBNAME" -c "GRANT \"$NAME\" TO \"$ADMIN\";"
  # Owned objects and privileges are per database, and DROP ROLE refuses while
  # any remain anywhere, so every database is swept, not only the platform's.
  for db in $(all_databases); do
    psql_ "$db" -c "REASSIGN OWNED BY \"$NAME\" TO \"$ADMIN\";" -c "DROP OWNED BY \"$NAME\";"
  done
  psql_ "$DBNAME" -c "DROP ROLE \"$NAME\";"
  echo "Dropped role $NAME from every database on $DB."
  exit 0
fi

KNOWN=$(all_databases)
case "${DATABASES:-$DBNAME}" in
  all) TARGETS="$KNOWN" ;;
  *)   TARGETS=$(printf '%s' "${DATABASES:-$DBNAME}" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -v '^$') ;;
esac
for db in $TARGETS; do
  grep -qx "$db" <<<"$KNOWN" || { echo "There is no database named '$db' on $DB. It has: $(echo "$KNOWN" | tr '\n' ' ')"; exit 1; }
done

# Granting inside a database takes the privileges of its owner. A database
# added by hand is owned by its application role, so the master has to be a
# member of that role; refuse up front, before the password is touched, rather
# than fail halfway through the grants.
db_owner() { psql_ "$1" -Atc "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = current_database()"; }
for db in $TARGETS; do
  OWNER=$(db_owner "$db")
  [ "$OWNER" = "$ADMIN" ] || [ "$(psql_ "$db" -Atc "SELECT pg_has_role(current_user, '$OWNER', 'USAGE')")" = t ] || {
    echo "$ADMIN cannot grant on $db: it is owned by $OWNER, and $ADMIN is not a member of that role."
    echo "Once, as $ADMIN:  GRANT \"$OWNER\" TO \"$ADMIN\";   then run this again."
    exit 1
  }
done

# NOSUPERUSER is deliberately NOT in the ALTER ROLE below, and adding it back
# breaks this script on RDS. PostgreSQL requires the real SUPERUSER attribute to
# *mention* SUPERUSER or NOSUPERUSER in ALTER ROLE at all — even to set it to the
# value the role already has — and the RDS master user has rds_superuser, which
# is not the same thing. The result is:
#
#   ERROR:  permission denied to alter role
#   DETAIL: Only roles with the SUPERUSER attribute may change the SUPERUSER attribute.
#
# Nothing is lost: CREATE ROLE produces a non-superuser, and no principal reachable
# from here could grant that attribute in the first place. NOCREATEDB and
# NOCREATEROLE stay, because CREATEROLE is enough to set those and they are worth
# asserting on a role that may already exist.
if [ "${PASSWORD:-}" = keep ]; then
  [ "$(psql_ "$DBNAME" -Atc "SELECT 1 FROM pg_roles WHERE rolname = '$NAME'")" = 1 ] \
    || { echo "PASSWORD=keep needs an existing role, and there is no role named $NAME on $DB."; exit 1; }
  PASS=""
  ROLE_SQL="ALTER ROLE \"$NAME\" WITH LOGIN NOCREATEDB NOCREATEROLE;"
else
  PASS="${PASSWORD:-$(openssl rand -base64 36 | tr -d '/+=' | cut -c1-28)}"
  ROLE_SQL="ALTER ROLE \"$NAME\" WITH LOGIN PASSWORD '${PASS//\'/\'\'}' NOCREATEDB NOCREATEROLE;"
fi
if [ "$MODE" = readonly ]; then TABLES="SELECT"; SEQS="SELECT"; else TABLES="SELECT, INSERT, UPDATE, DELETE"; SEQS="USAGE, SELECT"; fi

psql_ "$DBNAME" \
  -c "DO \$\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$NAME') THEN CREATE ROLE \"$NAME\"; END IF; END \$\$;" \
  -c "$ROLE_SQL"

for db in $TARGETS; do
  psql_ "$db" \
    -c "GRANT CONNECT ON DATABASE \"$db\" TO \"$NAME\";" \
    -c "GRANT USAGE ON SCHEMA public TO \"$NAME\";" \
    -c "GRANT $TABLES ON ALL TABLES IN SCHEMA public TO \"$NAME\";" \
    -c "GRANT $SEQS ON ALL SEQUENCES IN SCHEMA public TO \"$NAME\";" \
    -c "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT $TABLES ON TABLES TO \"$NAME\";" \
    -c "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT $SEQS ON SEQUENCES TO \"$NAME\";"

  # The default privileges above cover tables the master creates. In a
  # database added by hand the application role's migrations create them, so
  # that role's default privileges are the ones that matter; without these
  # the person sees today's tables and none created after.
  OWNER=$(db_owner "$db")
  [ "$OWNER" = "$ADMIN" ] || psql_ "$db" \
    -c "ALTER DEFAULT PRIVILEGES FOR ROLE \"$OWNER\" IN SCHEMA public GRANT $TABLES ON TABLES TO \"$NAME\";" \
    -c "ALTER DEFAULT PRIVILEGES FOR ROLE \"$OWNER\" IN SCHEMA public GRANT $SEQS ON SEQUENCES TO \"$NAME\";"
done

cat <<EOF

  Role       $NAME  ($MODE) on $DB
  Databases  $(echo "$TARGETS" | tr '\n' ' ')
  Password   ${PASS:-unchanged}
EOF
[ -z "$PASS" ] || cat <<EOF
             Shown once; hand it over through a channel you would use for a password, then close this terminal.
EOF
cat <<EOF
             The user connects with:  qa-db psql $DB      (PGUSER=$NAME if their login differs;
                                                          PGDATABASE=<name> for a database other than $DBNAME)
EOF
