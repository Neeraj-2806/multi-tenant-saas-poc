
#!/usr/bin/env bash
# V2 PostgreSQL provisioning.
# Creates or safely resumes the tenant PostgreSQL role and schema.
# Also creates the tenant credentials Secret and verifies isolation.

provision_postgres() {
  log "Provisioning PostgreSQL role $DB_USER and schema $SCHEMA"

  # Reuse the existing password if the tenant Secret already exists.
  # Otherwise, generate a new random password.
  DB_PASSWORD="$(secret_value "$TENANT" "$DB_SECRET" password)"
  [[ -n "$DB_PASSWORD" ]] || DB_PASSWORD="$(openssl rand -hex 24)"

  # Create the tenant role if it does not exist.
  # If it exists, update its password and enforce restricted privileges.
  {
    printf "\\\\set u '%s'\n" "$DB_USER"
    printf "\\\\set s '%s'\n" "$SCHEMA"
    printf "\\\\set pw '%s'\n" "$DB_PASSWORD"

    cat <<'SQL'
SELECT format(
  'CREATE ROLE %I LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION',
  :'u', :'pw'
)
WHERE NOT EXISTS (
  SELECT 1 FROM pg_roles WHERE rolname = :'u'
) \gexec

SELECT format(
  'ALTER ROLE %I LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION',
  :'u', :'pw'
)
WHERE EXISTS (
  SELECT 1 FROM pg_roles WHERE rolname = :'u'
) \gexec

-- Create the tenant schema if it does not exist.
SELECT format(
  'CREATE SCHEMA IF NOT EXISTS %I AUTHORIZATION %I',
  :'s', :'u'
) \gexec

-- Ensure the tenant role owns its schema, including on retries.
SELECT format(
  'ALTER SCHEMA %I OWNER TO %I',
  :'s', :'u'
) \gexec

-- Set the tenant's default schema.
SELECT format(
  'ALTER ROLE %I SET search_path = %I',
  :'u', :'s'
) \gexec
SQL
  } | psql_admin

  # Store tenant database credentials in Kubernetes.
  write_secret "$TENANT" "$DB_SECRET" "$DB_USER" "$DB_PASSWORD"

  # Verify 1: tenant can log in over TCP using its stored password.
  local who

  who="$(printf '%s\n' "$DB_PASSWORD" |
    kubectl exec -i -n "$PG_NS" "$PG_POD" -c postgres -- \
      sh -c '
        IFS= read -r PGPASSWORD
        export PGPASSWORD
        psql -h "$2" -U "$0" -d "$1" -tAc "select current_schema()"
      ' "$DB_USER" "$PG_DB" "$PG_RW_SVC" 2>&1)" \
    || die "Tenant DB login failed: $who"

  [[ "$who" == "$SCHEMA" ]] \
    || die "Tenant DB login works but current_schema is '$who' (expected $SCHEMA)"

  # Verify 2: tenant cannot access another tenant's schema.
  local leaks

  leaks="$({
    printf "\\\\set u '%s'\n" "$DB_USER"
    printf "\\\\set s '%s'\n" "$SCHEMA"

    cat <<'SQL'
SELECT nspname
FROM pg_namespace
WHERE nspname LIKE 'tenant\_%'
  AND nspname <> :'s'
  AND has_schema_privilege(:'u', oid, 'USAGE');
SQL
  } | psql_admin -tA)"

  [[ -z "$leaks" ]] \
    || die "ISOLATION FAILURE: $DB_USER can use schema(s): $leaks"

  log "PostgreSQL OK: login works and no access to other tenant schemas."
}
