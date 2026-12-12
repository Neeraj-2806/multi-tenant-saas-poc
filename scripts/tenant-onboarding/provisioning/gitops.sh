
#!/usr/bin/env bash
# V2 GitOps functions.
# Registration creates a request directory.
# Argo CD deployment is enabled only after successful provisioning
# and promotion into gitops/tenants/.

generate_values() {
  log "Generating tenant request files for $TENANT"

  local stage="$WORK/stage"
  local request_target="$ROOT/gitops/tenant-requests/$TENANT"

  # Never overwrite an existing tenant request.
  [[ ! -e "$request_target" ]] \
    || die "Tenant request already exists: $request_target"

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

  # This file describes the tenant but is not yet visible
  # to the existing Argo CD ApplicationSet.
  cat > "$stage/tenant.yaml" <<YAML
tenant: $TENANT
schema: $SCHEMA
YAML

  mkdir -p "$ROOT/gitops/tenant-requests"

  # Move the completed staging directory into the request location.
  mv "$stage" "$request_target"

  log "Tenant request created: gitops/tenant-requests/$TENANT"
}

register_in_git() {
  local request_target="gitops/tenant-requests/$TENANT"
  local attempt

  [[ -d "$ROOT/$request_target" ]] \
    || die "Tenant request directory not found: $request_target"

  log "Committing $request_target"

  git -C "$ROOT" add -- "$request_target"

  git -C "$ROOT" commit -q \
    -m "Register tenant request $TENANT" \
    -- "$request_target"

  if [[ "$PUSH" -eq 1 ]]; then
    for attempt in 1 2 3; do
      log "Fetching latest GitHub branch..."

      git -C "$ROOT" fetch origin "$GIT_BRANCH" \
        || die "Unable to fetch latest GitHub branch."

      log "Rebasing onto origin/$GIT_BRANCH..."

      if ! git -C "$ROOT" rebase "origin/$GIT_BRANCH"; then
        git -C "$ROOT" rebase --abort >/dev/null 2>&1 || true
        die "Rebase conflict. Manual resolution is required."
      fi

      log "Pushing tenant registration..."

      if git -C "$ROOT" push origin "$GIT_BRANCH"; then
        log "Tenant request pushed to origin/$GIT_BRANCH"
        return 0
      fi

      warn "Push attempt $attempt failed. Retrying..."
    done

    die "Push failed after 3 attempts."
  else
    log "Committed locally only (--no-push)."
    log "Push with: git push origin $GIT_BRANCH"
  fi
}
# -----------------------------------------------------------------
# Post-deployment verification.
# Call this only after the tenant has been promoted into gitops/tenants/.
# -----------------------------------------------------------------

wait_and_verify() {
  kubectl annotate applicationset "$APPSET_NAME" -n "$APPSET_NS" \
    argocd.argoproj.io/application-set-refresh=true \
    --overwrite >/dev/null 2>&1 || true

  log "Waiting for Argo CD to create the three applications."

  local n=0 i apps

  for i in $(seq 1 30); do
    apps="$(kubectl get applications -n "$APPSET_NS" \
      -o name 2>/dev/null || true)"

    n="$(grep -c "/${TENANT}-" <<<"$apps" || true)"

    [[ "$n" -ge 3 ]] && break

    sleep 10
  done

  if [[ "$n" -lt 3 ]]; then
    warn "Applications not generated yet."
    warn "Check: kubectl get applications -n $APPSET_NS"
    return 0
  fi

  local d

  for d in asset-service incident-service frontend; do
    for i in $(seq 1 30); do
      kubectl get deploy "$d" -n "$TENANT" \
        >/dev/null 2>&1 && break

      sleep 10
    done

    kubectl rollout status "deploy/$d" -n "$TENANT" \
      --timeout=240s || warn "$d not ready yet"
  done

  log "Checking NATS consumer and application logs."

  local consumers logs

  consumers="$(kubectl exec -n nats deploy/nats-box -- \
    nats --server nats://nats:4222 consumer ls ASSET_EVENTS \
    2>/dev/null || true)"

  if grep -q "incident_${SCHEMA}" <<<"$consumers"; then
    echo "  NATS consumer incident_${SCHEMA}: present"
  else
    warn "NATS consumer incident_${SCHEMA} not found yet."
  fi

  for d in asset-service incident-service; do
    logs="$(kubectl logs "deploy/$d" -n "$TENANT" \
      --tail=200 2>/dev/null || true)"

    if grep -qiE \
      'wrongpass|noperm|ECONNREFUSED|password authentication failed' \
      <<<"$logs"; then
      warn "$d logs show an authentication or connection error."
      warn "Check: kubectl logs deploy/$d -n $TENANT"
    else
      echo "  $d logs: no auth/connection errors in the last 200 lines"
    fi
  done
}
