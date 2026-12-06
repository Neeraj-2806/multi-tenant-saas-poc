#!/usr/bin/env bash
# provisioning/preflight.sh - read-only checks; changes nothing
# Sourced by onboard-tenant.sh (do not run directly).

preflight() {
  log "Preflight checks for $TENANT (schema=$SCHEMA)"

  for c in kubectl git openssl sha256sum base64 awk sed; do
    command -v "$c" >/dev/null || die "Required tool missing: $c"
  done
  kubectl get ns --request-timeout=10s >/dev/null 2>&1 || die "Kubernetes cluster unreachable"

  # Namespace: if it exists it must have been created by this script (protects platform/tenant-b).
  if kubectl get ns "$TENANT" >/dev/null 2>&1; then
    local owned
    owned="$(kubectl get ns -l onboarded-by=onboard-tenant -o name 2>/dev/null || true)"
    grep -qx "namespace/$TENANT" <<<"$owned" \
      || die "Namespace $TENANT exists but was not created by this script. Refusing."
    log "Namespace $TENANT exists (created by this script earlier): resuming"
  fi

  [[ ! -f "$TARGET/tenant.yaml" ]] || die "$TENANT is already registered ($TARGET/tenant.yaml exists)."

  # Postgres: admin access through the CNPG pod, and it must be the primary.
  local out
  out="$(psql_admin -tA -c "select current_user || '|' || pg_is_in_recovery()" </dev/null 2>&1)" \
    || die "Cannot run SQL as postgres in $PG_NS/$PG_POD: $out"
  [[ "$out" == "postgres|f" || "$out" == "postgres|false" ]] || die "Unexpected Postgres identity/state: '$out' (expected postgres|f or postgres|false)"

  # Dragonfly: ACL Secret, template user with a SHA-256 hash, and the Deployment.
  local acl tline
  acl="$(secret_value "$DF_NS" "$DF_ACL_SECRET" 'dragonfly\.acl')"
  [[ -n "$acl" ]] || die "Secret $DF_NS/$DF_ACL_SECRET has no key $DF_ACL_KEY"
  tline="$(grep "^user ${DF_TEMPLATE_USER} " <<<"$acl" | head -1 || true)"
  [[ -n "$tline" ]] || die "Template user $DF_TEMPLATE_USER not found in the ACL"
  grep -Eq ' #[0-9a-f]{64}( |$)' <<<"$tline" \
    || die "Template user $DF_TEMPLATE_USER has no 64-character SHA-256 hash. Fix its ACL line first."
  kubectl get deploy -n "$DF_NS" "$DF_DEPLOY" >/dev/null 2>&1 || die "Deployment $DF_NS/$DF_DEPLOY not found"

  # Argo CD ApplicationSet.
  kubectl get applicationset -n "$APPSET_NS" "$APPSET_NAME" >/dev/null 2>&1 \
    || die "ApplicationSet $APPSET_NS/$APPSET_NAME not found"

  # NATS stream (warning only: the incident service creates its own consumer).
  kubectl exec -n nats deploy/nats-box -- nats --server nats://nats:4222 stream info ASSET_EVENTS \
    >/dev/null 2>&1 || warn "Could not confirm JetStream stream ASSET_EVENTS (nats-box check failed)"

  # Git.
  git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$ROOT is not a git repository"
  if [[ "$PUSH" -eq 1 ]]; then
    [[ "$(git -C "$ROOT" branch --show-current)" == "$GIT_BRANCH" ]] \
      || die "Not on branch $GIT_BRANCH (the ApplicationSet tracks it). Switch, or use --no-push."
    timeout 20 git -C "$ROOT" ls-remote origin HEAD >/dev/null 2>&1 || die "Cannot reach git remote 'origin'"
  fi
  if git -C "$ROOT" check-ignore -q "gitops/tenants/$TENANT/tenant.yaml"; then
    die "gitops/tenants/$TENANT/tenant.yaml is git-ignored; the tenant could never be registered"
  fi

  log "Preflight passed"
}
