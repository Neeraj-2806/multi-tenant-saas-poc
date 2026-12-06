#!/usr/bin/env bash
# provisioning/postgres.sh - PostgreSQL role, schema, Secret, login and isolation checks
# Sourced by onboard-tenant.sh (do not run directly).

provision_postgres() {
  log "PostgreSQL role $DB_USER and schema $SCHEMA"
  DB_PASSWORD="$(secret_value "$TENANT" "$DB_SECRET" password)"
  [[ -n "$DB_PASSWORD" ]] || DB_PASSWORD="$(openssl rand -hex 24)"

  {
    printf "\\\\set u '%s'\n" "$DB_USER"
    printf "\\\\set s '%s'\n" "$SCHEMA"
    printf "\\\\set pw '%s'\n" "$DB_PASSWORD"
    cat <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'u', :'pw')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'u') \gexec
SELECT format('ALTER ROLE %I LOGIN PASSWORD %L', :'u', :'pw')
 WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'u') \gexec
SELECT format('CREATE SCHEMA IF NOT EXISTS %I AUTHORIZATION %I', :'s', :'u') \gexec
SELECT format('ALTER ROLE %I SET search_path = %I', :'u', :'s') \gexec
SQL
  } | psql_admin

  write_secret "$TENANT" "$DB_SECRET" "$DB_USER" "$DB_PASSWORD"

  # Verify 1: the new role can log in over TCP with the stored password (password via stdin).
  local who
  who="$(printf '%s\n' "$DB_PASSWORD" | kubectl exec -i -n "$PG_NS" "$PG_POD" -c postgres -- \
    sh -c 'IFS= read -r PGPASSWORD; export PGPASSWORD; psql -h "$2" -U "$0" -d "$1" -tAc "select current_schema()"' \
    "$DB_USER" "$PG_DB" "$PG_RW_SVC" 2>&1)" || die "Tenant DB login failed: $who"
  [[ "$who" == "$SCHEMA" ]] || die "Tenant DB login works but current_schema is '$who' (expected $SCHEMA)"

  # Verify 2: isolation - the new role must have no access to any other tenant schema.
  local leaks
  leaks="$({
    printf "\\\\set u '%s'\n" "$DB_USER"
    printf "\\\\set s '%s'\n" "$SCHEMA"
    cat <<'SQL'
SELECT nspname FROM pg_namespace
 WHERE nspname LIKE 'tenant\_%' AND nspname <> :'s'
   AND has_schema_privilege(:'u', oid, 'USAGE');
SQL
  } | psql_admin -tA)"
  [[ -z "$leaks" ]] || die "ISOLATION FAILURE: $DB_USER can use schema(s): $leaks"
  log "PostgreSQL OK: login works, no access to other tenant schemas"
}
