#!/usr/bin/env bash
# provisioning/dragonfly.sh - Dragonfly ACL user + Secret, shared-ACL update with backup/rollback
# Sourced by onboard-tenant.sh (do not run directly).

rollback_dragonfly() {
  warn "Restoring previous Dragonfly ACL from $BACKUP_FILE"
  kubectl create secret generic "$DF_ACL_SECRET" -n "$DF_NS" \
    --from-file="$DF_ACL_KEY=$BACKUP_FILE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl rollout restart "deploy/$DF_DEPLOY" -n "$DF_NS" >/dev/null
  kubectl rollout status "deploy/$DF_DEPLOY" -n "$DF_NS" --timeout=180s || true
}

provision_dragonfly() {
  log "Dragonfly ACL user $CACHE_USER (prefix tenant:${SCHEMA}:*)"
  CACHE_PASSWORD="$(secret_value "$TENANT" "$CACHE_SECRET" password)"
  [[ -n "$CACHE_PASSWORD" ]] || CACHE_PASSWORD="$(openssl rand -hex 24)"

  local hash old template line new
  hash="$(printf '%s' "$CACHE_PASSWORD" | sha256sum | cut -d' ' -f1)"
  old="$(secret_value "$DF_NS" "$DF_ACL_SECRET" 'dragonfly\.acl')"

  mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
  BACKUP_FILE="$BACKUP_DIR/dragonfly-acl-$(date +%Y%m%d-%H%M%S).acl"
  printf '%s\n' "$old" > "$BACKUP_FILE"; chmod 600 "$BACKUP_FILE"
  log "Previous ACL backed up to $BACKUP_FILE"

  # New line = the template tenant's line with names swapped and the password hash replaced.
  template="$(grep "^user ${DF_TEMPLATE_USER} " <<<"$old" | head -1)"
  line="$(sed -E -e "s/${TEMPLATE_SCHEMA}/${SCHEMA}/g" -e "s/#[0-9a-f]{64}/#${hash}/" <<<"$template")"
  grep -q "^user ${CACHE_USER} " <<<"$line" || die "Generated ACL line has an unexpected user name"
  grep -q "~tenant:${SCHEMA}:\*" <<<"$line"  || die "Generated ACL line has an unexpected key prefix"

  new="$(grep -v "^user ${CACHE_USER} " <<<"$old" || true)"
  printf '%s\n%s\n' "$new" "$line" > "$WORK/acl.new"

  # Safety: every pre-existing user (except this tenant's) must still be present.
  local missing
  missing="$(comm -23 <(acl_users <<<"$old" | grep -vx "$CACHE_USER" || true) <(acl_users < "$WORK/acl.new"))"
  [[ -z "$missing" ]] || die "New ACL would drop existing users: $missing"
  [[ "$(grep -c "^user ${CACHE_USER} " "$WORK/acl.new")" -eq 1 ]] || die "New ACL does not contain exactly one $CACHE_USER line"

  # The app Secret first, so a partial run never leaves an ACL user with no Secret behind.
  write_secret "$TENANT" "$CACHE_SECRET" "$CACHE_USER" "$CACHE_PASSWORD"

  if diff -q <(printf '%s\n' "$old") "$WORK/acl.new" >/dev/null 2>&1; then
    log "Dragonfly ACL already up to date: no restart needed"
    return 0
  fi

  kubectl create secret generic "$DF_ACL_SECRET" -n "$DF_NS" \
    --from-file="$DF_ACL_KEY=$WORK/acl.new" --dry-run=client -o yaml | kubectl apply -f - >/dev/null

  log "Restarting Dragonfly to load the new ACL (shared cache is briefly unavailable; it refills from Postgres)"
  kubectl rollout restart "deploy/$DF_DEPLOY" -n "$DF_NS" >/dev/null
  if ! kubectl rollout status "deploy/$DF_DEPLOY" -n "$DF_NS" --timeout=180s; then
    rollback_dragonfly
    die "Dragonfly did not become ready with the new ACL; previous ACL restored. Tenants A and B should recover."
  fi
}
