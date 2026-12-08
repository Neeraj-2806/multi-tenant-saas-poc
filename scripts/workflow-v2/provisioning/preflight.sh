
#!/usr/bin/env bash
# V2 preflight: verify registered tenant and shared infrastructure.
# Read-only: does not create or modify resources.

preflight() {
  log "V2 preflight checks for $TENANT"

  # Required tools
  for c in kubectl openssl sha256sum base64 awk sed grep head diff comm; do
    command -v "$c" >/dev/null || die "Required tool missing: $c"
  done

  # Kubernetes connectivity
  kubectl get ns --request-timeout=10s >/dev/null 2>&1 \
    || die "Kubernetes cluster unreachable"

  # Verify the tenant request exists
  [[ -f "$TARGET/tenant.yaml" ]] \
    || die "Tenant registration not found: $TARGET/tenant.yaml"

  grep -qx "tenant: $TENANT" "$TARGET/tenant.yaml" \
    || die "Tenant name in tenant.yaml does not match $TENANT"

  grep -qx "schema: $SCHEMA" "$TARGET/tenant.yaml" \
    || die "Schema in tenant.yaml does not match $SCHEMA"

  # Existing namespace must belong to our onboarding process
  if kubectl get ns "$TENANT" >/dev/null 2>&1; then
    local owner

    owner="$(kubectl get ns "$TENANT" \
      -o jsonpath='{.metadata.labels.onboarded-by}' 2>/dev/null || true)"

    [[ "$owner" == "onboard-tenant" ]] \
      || die "Namespace $TENANT exists but is not owned by onboarding."

    log "Existing tenant namespace is safe to resume."
  fi

  # PostgreSQL must be reachable and primary
  local out

  if ! out="$(psql_admin -tA \
    -c "select current_user || '|' || pg_is_in_recovery()" \
    </dev/null 2>&1)"; then
    die "Cannot connect to PostgreSQL: $out"
  fi

  [[ "$out" == "postgres|f" || "$out" == "postgres|false" ]] \
    || die "PostgreSQL is not in the expected primary state: $out"

  # Dragonfly ACL Secret and template user
  local acl tline

  acl="$(secret_value "$DF_NS" "$DF_ACL_SECRET" 'dragonfly\.acl')"

  [[ -n "$acl" ]] \
    || die "Dragonfly ACL Secret or ACL file is missing."

  tline="$(grep "^user ${DF_TEMPLATE_USER} " <<<"$acl" | head -1 || true)"

  [[ -n "$tline" ]] \
    || die "Dragonfly template user $DF_TEMPLATE_USER not found."

  grep -Eq ' #[0-9a-f]{64}( |$)' <<<"$tline" \
    || die "Dragonfly template user does not have a valid SHA-256 hash."

  kubectl get deploy -n "$DF_NS" "$DF_DEPLOY" >/dev/null 2>&1 \
    || die "Dragonfly Deployment not found."

  # NATS stream check (warning only)
  kubectl exec -n nats deploy/nats-box -- \
    nats --server nats://nats:4222 stream info ASSET_EVENTS \
    >/dev/null 2>&1 \
    || warn "Could not confirm NATS stream ASSET_EVENTS."

  log "V2 preflight passed."
}
