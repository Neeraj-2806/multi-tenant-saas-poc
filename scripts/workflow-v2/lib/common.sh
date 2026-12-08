#!/usr/bin/env bash
# lib/common.sh - logging and helper functions. Sourced by onboard-tenant.sh (do not run directly).

log()  { printf '==> %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

secret_value() {   # ns name key  -> decoded value or empty
  kubectl get secret -n "$1" "$2" -o "jsonpath={.data.$3}" 2>/dev/null | base64 -d 2>/dev/null || true
}

psql_admin() {     # SQL on stdin, runs as postgres inside the CNPG pod
  kubectl exec -i -n "$PG_NS" "$PG_POD" -c postgres -- \
    psql -U postgres -d "$PG_DB" -v ON_ERROR_STOP=1 -q "$@"
}

write_secret() {   # ns name username password   (values go via files, not argv)
  printf '%s' "$3" > "$WORK/secret-user"
  printf '%s' "$4" > "$WORK/secret-pass"
  kubectl create secret generic "$2" -n "$1" \
    --from-file=username="$WORK/secret-user" \
    --from-file=password="$WORK/secret-pass" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}

acl_users() { awk '/^user /{print $2}' | sort -u; }
