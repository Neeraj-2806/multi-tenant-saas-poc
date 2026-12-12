
#!/usr/bin/env bash
# V2 Dragonfly provisioning.
# Creates a tenant ACL user and Secret.
# Protects shared ACL updates with a Kubernetes Lease.
# Preserves existing users and supports rollback.

# Shared lock information
DF_LOCK_NAME="dragonfly-acl-update"
DF_LOCK_HELD=0
DF_LOCK_HOLDER=""

# --------------------------------------------------
# Timestamp helper
# --------------------------------------------------

dragonfly_lease_now() {
  printf '%s.000000Z' "$(date -u +%Y-%m-%dT%H:%M:%S)"
}

# --------------------------------------------------
# Acquire Kubernetes Lease
# --------------------------------------------------

acquire_dragonfly_lock() {
  local now rv holder renew duration transitions
  local now_epoch renew_epoch age

  now="$(dragonfly_lease_now)"
  DF_LOCK_HOLDER="${HOSTNAME:-tenant-onboarding}-$$"

  log "Acquiring Dragonfly ACL lock..."

  # Attempt to create a new Lease.
  if kubectl create -f - >/dev/null 2>&1 <<EOF
apiVersion: coordination.k8s.io/v1
kind: Lease
metadata:
  name: ${DF_LOCK_NAME}
  namespace: ${DF_NS}
  labels:
    app.kubernetes.io/managed-by: tenant-onboarding
spec:
  holderIdentity: "${DF_LOCK_HOLDER}"
  leaseDurationSeconds: 3600
  acquireTime: "${now}"
  renewTime: "${now}"
  leaseTransitions: 0
EOF
  then
    DF_LOCK_HELD=1
    log "Dragonfly ACL lock acquired."
    return 0
  fi

  # Lease already exists. Inspect it.
  rv="$(kubectl get lease "$DF_LOCK_NAME" -n "$DF_NS" \
    -o jsonpath='{.metadata.resourceVersion}' 2>/dev/null)" \
    || die "Could not create or inspect Dragonfly ACL Lease. Check Kubernetes permissions."

  holder="$(kubectl get lease "$DF_LOCK_NAME" -n "$DF_NS" \
    -o jsonpath='{.spec.holderIdentity}')"

  renew="$(kubectl get lease "$DF_LOCK_NAME" -n "$DF_NS" \
    -o jsonpath='{.spec.renewTime}')"

  duration="$(kubectl get lease "$DF_LOCK_NAME" -n "$DF_NS" \
    -o jsonpath='{.spec.leaseDurationSeconds}')"

  transitions="$(kubectl get lease "$DF_LOCK_NAME" -n "$DF_NS" \
    -o jsonpath='{.spec.leaseTransitions}')"

  [[ -n "$renew" && "$duration" =~ ^[0-9]+$ && "$duration" -gt 0 ]] \
    || die "Existing Dragonfly Lease has invalid expiration information. Inspect it manually."

  renew_epoch="$(date -u -d "$renew" +%s 2>/dev/null)" \
    || die "Could not parse existing Lease renewal timestamp: $renew"

  now_epoch="$(date -u +%s)"
  age=$((now_epoch - renew_epoch))

  # Do not take over an active lock.
  if [[ "$age" -lt "$duration" ]]; then
    die "Dragonfly ACL lock is held by ${holder}. Try again after the lock expires."
  fi

  # Recover expired Lease using resourceVersion.
  log "Previous Dragonfly ACL lock has expired. Attempting recovery."

  [[ "$transitions" =~ ^[0-9]+$ ]] || transitions=0
  transitions=$((transitions + 1))

  now="$(dragonfly_lease_now)"

  if ! kubectl replace -f - >/dev/null <<EOF
apiVersion: coordination.k8s.io/v1
kind: Lease
metadata:
  name: ${DF_LOCK_NAME}
  namespace: ${DF_NS}
  resourceVersion: "${rv}"
  labels:
    app.kubernetes.io/managed-by: tenant-onboarding
spec:
  holderIdentity: "${DF_LOCK_HOLDER}"
  leaseDurationSeconds: 3600
  acquireTime: "${now}"
  renewTime: "${now}"
  leaseTransitions: ${transitions}
EOF
  then
    die "Could not recover expired Dragonfly Lease. Another workflow may have changed it."
  fi

  DF_LOCK_HELD=1
  log "Expired Dragonfly ACL lock recovered successfully."
}

# --------------------------------------------------
# Release Kubernetes Lease
# --------------------------------------------------

release_dragonfly_lock() {
  [[ "$DF_LOCK_HELD" -eq 1 ]] || return 0

  local current

  current="$(kubectl get lease "$DF_LOCK_NAME" \
    -n "$DF_NS" \
    -o jsonpath='{.spec.holderIdentity}' 2>/dev/null || true)"

  if [[ "$current" == "$DF_LOCK_HOLDER" ]]; then
    kubectl delete lease "$DF_LOCK_NAME" \
      -n "$DF_NS" --wait=false >/dev/null 2>&1 \
      || warn "Could not release Dragonfly ACL lock."
  else
    warn "Lease ownership changed. Not deleting another workflow's lock."
  fi

  DF_LOCK_HELD=0
  log "Dragonfly ACL lock cleanup completed."
}

# --------------------------------------------------
# Exit cleanup
# --------------------------------------------------

dragonfly_exit_cleanup() {
  release_dragonfly_lock

  if [[ -n "${WORK:-}" ]]; then
    rm -rf "$WORK"
  fi
}

# --------------------------------------------------
# Rollback previous ACL
# --------------------------------------------------

rollback_dragonfly() {
  warn "Restoring previous Dragonfly ACL."

  if [[ -z "${BACKUP_FILE:-}" || ! -s "$BACKUP_FILE" ]]; then
    warn "Previous ACL backup is missing. Manual recovery is required."
    return 1
  fi

  if ! kubectl create secret generic "$DF_ACL_SECRET" \
    -n "$DF_NS" \
    --from-file="$DF_ACL_KEY=$BACKUP_FILE" \
    --dry-run=client -o yaml |
    kubectl apply -f - >/dev/null
  then
    warn "Could not restore previous ACL Secret."
    return 1
  fi

  if ! kubectl rollout restart "deploy/$DF_DEPLOY" \
    -n "$DF_NS" >/dev/null
  then
    warn "Could not restart Dragonfly during rollback."
    return 1
  fi

  if ! kubectl rollout status "deploy/$DF_DEPLOY" \
    -n "$DF_NS" --timeout=180s
  then
    warn "Dragonfly rollback rollout did not become ready."
    return 1
  fi

  log "Previous Dragonfly ACL restored successfully."
}

# --------------------------------------------------
# Main provisioning function
# --------------------------------------------------

provision_dragonfly() {
  log "Provisioning Dragonfly ACL user: $CACHE_USER"

  # Register cleanup handler.
  trap dragonfly_exit_cleanup EXIT

  # Acquire shared ACL lock.
  acquire_dragonfly_lock

  # Reuse existing password or generate a new one.
  CACHE_PASSWORD="$(secret_value "$TENANT" "$CACHE_SECRET" password)"
  [[ -n "$CACHE_PASSWORD" ]] \
    || CACHE_PASSWORD="$(openssl rand -hex 24)"

  local hash old template line new missing template_count

  hash="$(printf '%s' "$CACHE_PASSWORD" |
    sha256sum | cut -d' ' -f1)"

  # Read current shared ACL.
  old="$(secret_value "$DF_NS" "$DF_ACL_SECRET" 'dragonfly\.acl')"

  [[ -n "$old" ]] \
    || die "Existing Dragonfly ACL Secret is missing or empty."

  # Back up existing ACL.
  mkdir -p "$BACKUP_DIR"
  chmod 700 "$BACKUP_DIR"

  BACKUP_FILE="$BACKUP_DIR/dragonfly-acl-$(date +%Y%m%d-%H%M%S).acl"

  printf '%s\n' "$old" > "$BACKUP_FILE"
  chmod 600 "$BACKUP_FILE"

  log "Previous ACL backed up."

  # Verify template user exists exactly once.
  template_count="$(grep -c "^user ${DF_TEMPLATE_USER} " <<<"$old" || true)"

  [[ "$template_count" -eq 1 ]] \
    || die "Expected exactly one Dragonfly template user: $DF_TEMPLATE_USER"

  template="$(grep "^user ${DF_TEMPLATE_USER} " <<<"$old")"

  # Generate tenant-specific ACL entry.
  line="$(sed -E \
    -e "s/${TEMPLATE_SCHEMA}/${SCHEMA}/g" \
    -e "s/#[0-9a-f]{64}/#${hash}/" \
    <<<"$template")"

  # Validate generated ACL entry.
  grep -q "^user ${CACHE_USER} " <<<"$line" \
    || die "Generated ACL username is incorrect."

  grep -Fq "~tenant:${SCHEMA}:*" <<<"$line" \
    || die "Generated ACL key prefix is incorrect."

  grep -Eq " #[0-9a-f]{64}( |$)" <<<"$line" \
    || die "Generated ACL password hash is invalid."

  # Remove old tenant entry and add the new one.
  new="$(grep -v "^user ${CACHE_USER} " <<<"$old" || true)"

  printf '%s\n%s\n' "$new" "$line" > "$WORK/acl.new"

  # Verify existing users are preserved.
  missing="$(comm -23 \
    <(acl_users <<<"$old" | grep -vx "$CACHE_USER" || true) \
    <(acl_users < "$WORK/acl.new"))"

  [[ -z "$missing" ]] \
    || die "New ACL would remove existing users: $missing"

  # Verify exactly one tenant user entry exists.
  [[ "$(grep -c "^user ${CACHE_USER} " "$WORK/acl.new")" -eq 1 ]] \
    || die "Generated ACL does not contain exactly one $CACHE_USER entry."

  # Save tenant credentials before changing shared ACL.
  write_secret "$TENANT" "$CACHE_SECRET" \
    "$CACHE_USER" "$CACHE_PASSWORD"

  # Avoid unnecessary restart if ACL is already correct.
  if diff -q <(printf '%s\n' "$old") "$WORK/acl.new" \
    >/dev/null 2>&1
  then
    log "Dragonfly ACL already up to date. No restart required."
    release_dragonfly_lock
    return 0
  fi

  # Apply updated shared ACL.
  log "Applying updated Dragonfly ACL."

  if ! kubectl create secret generic "$DF_ACL_SECRET" \
    -n "$DF_NS" \
    --from-file="$DF_ACL_KEY=$WORK/acl.new" \
    --dry-run=client -o yaml |
    kubectl apply -f - >/dev/null
  then
    warn "ACL update failed. Attempting rollback."
    rollback_dragonfly || warn "Manual Dragonfly ACL recovery may be required."
    die "Could not apply updated Dragonfly ACL."
  fi

  # Restart Dragonfly to load updated ACL.
  log "Restarting shared Dragonfly deployment."

  if ! kubectl rollout restart "deploy/$DF_DEPLOY" \
    -n "$DF_NS" >/dev/null
  then
    rollback_dragonfly || warn "Manual Dragonfly ACL recovery may be required."
    die "Dragonfly restart command failed."
  fi

  if ! kubectl rollout status "deploy/$DF_DEPLOY" \
    -n "$DF_NS" --timeout=180s
  then
    warn "Dragonfly rollout failed. Attempting rollback."

    rollback_dragonfly \
      || warn "Rollback failed. Manual recovery is required."

    die "Dragonfly did not become ready with the new ACL."
  fi

  log "Dragonfly provisioning completed successfully."
  release_dragonfly_lock
}
