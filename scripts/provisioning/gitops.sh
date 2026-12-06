#!/usr/bin/env bash
# provisioning/gitops.sh - values files, git commit/push, wait for Argo CD and verify
# Sourced by onboard-tenant.sh (do not run directly).

generate_values() {
  log "Generating values for $TENANT"
  local stage="$WORK/stage"
  mkdir -p "$stage/values"

  for SERVICE in asset-service incident-service; do
    cat > "$stage/values/$SERVICE.yaml" <<YAML
image:
  repository: $SERVICE
  tag: $IMAGE_TAG
  pullPolicy: Never

postgres:
  enabled: false
  createSchema: false
  externalHost: ${PG_RW_SVC}.${PG_NS}.svc.cluster.local
  database: $PG_DB
  schema: $SCHEMA
  user: $DB_USER
  auth:
    existingSecret: $DB_SECRET

cache:
  enabled: true
  url: redis://dragonfly.dragonfly.svc.cluster.local:6379
  username: $CACHE_USER
  existingSecret: $CACHE_SECRET
  ttlSeconds: 60

nats:
  enabled: true
  url: nats://nats.nats.svc.cluster.local:4222
  stream: ASSET_EVENTS
YAML
  done

  cat > "$stage/values/frontend.yaml" <<YAML
image:
  repository: frontend
  tag: $FRONTEND_TAG
  pullPolicy: Never

istio:
  enabled: false
YAML

  # tenant.yaml is what the ApplicationSet discovers; the template reads the 'tenant' key.
  cat > "$stage/tenant.yaml" <<YAML
tenant: $TENANT
schema: $SCHEMA
YAML

  mkdir -p "$ROOT/gitops/tenants"
  rm -rf "$TARGET"
  mv "$stage" "$TARGET"
}

register_in_git() {
  log "Committing gitops/tenants/$TENANT"
  git -C "$ROOT" add -- "gitops/tenants/$TENANT"
  git -C "$ROOT" commit -q -m "Onboard $TENANT" -- "gitops/tenants/$TENANT"
  if [[ "$PUSH" -eq 1 ]]; then
    git -C "$ROOT" push origin "$GIT_BRANCH"
    log "Pushed to origin/$GIT_BRANCH"
  else
    log "Committed locally only (--no-push). To register the tenant: git push origin $GIT_BRANCH"
  fi
}

# ----------------------------------------------------------------- verify
wait_and_verify() {
  kubectl annotate applicationset "$APPSET_NAME" -n "$APPSET_NS" \
    argocd.argoproj.io/application-set-refresh=true --overwrite >/dev/null 2>&1 || true

  log "Waiting for Argo CD to create the three applications (Git is polled periodically)"
  local n=0 i apps
  for i in $(seq 1 30); do
    apps="$(kubectl get applications -n "$APPSET_NS" -o name 2>/dev/null || true)"
    n="$(grep -c "/${TENANT}-" <<<"$apps" || true)"
    [[ "$n" -ge 3 ]] && break
    sleep 10
  done
  if [[ "$n" -lt 3 ]]; then
    warn "Applications not generated yet. Check: kubectl get applications -n $APPSET_NS"
    return 0
  fi

  local d
  for d in asset-service incident-service frontend; do
    for i in $(seq 1 30); do kubectl get deploy "$d" -n "$TENANT" >/dev/null 2>&1 && break; sleep 10; done
    kubectl rollout status "deploy/$d" -n "$TENANT" --timeout=240s || warn "$d not ready yet"
  done

  log "Checks"
  local consumers logs
  consumers="$(kubectl exec -n nats deploy/nats-box -- nats --server nats://nats:4222 consumer ls ASSET_EVENTS 2>/dev/null || true)"
  if grep -q "incident_${SCHEMA}" <<<"$consumers"; then
    echo "  NATS consumer incident_${SCHEMA}: present"
  else
    warn "NATS consumer incident_${SCHEMA} not found yet (incident service creates it at startup)"
  fi
  for d in asset-service incident-service; do
    logs="$(kubectl logs "deploy/$d" -n "$TENANT" --tail=200 2>/dev/null || true)"
    if grep -qiE 'wrongpass|noperm|ECONNREFUSED|password authentication failed' <<<"$logs"; then
      warn "$d logs show an auth/connection error: kubectl logs deploy/$d -n $TENANT"
    else
      echo "  $d logs: no auth/connection errors in the last 200 lines"
    fi
  done
}
