
#!/usr/bin/env bash
# V2 namespace provisioning.
# Creates a new tenant namespace or safely resumes one
# that was previously created by this onboarding process.

provision_namespace() {
  log "Provisioning namespace: $TENANT"

  # Check whether the namespace already exists.
  if kubectl get namespace "$TENANT" >/dev/null 2>&1; then

    log "Namespace $TENANT already exists. Checking ownership."

    local owner

    owner="$(kubectl get namespace "$TENANT" \
      -o jsonpath='{.metadata.labels.onboarded-by}')"

    [[ "$owner" == "onboard-tenant" ]] \
      || die "Refusing to use namespace $TENANT: not owned by onboarding."

    log "Existing namespace ownership verified."

  else

    log "Creating namespace $TENANT."

    kubectl create namespace "$TENANT"

    kubectl label namespace "$TENANT" \
      onboarded-by=onboard-tenant >/dev/null

  fi

  # Final ownership verification.
  local owner

  owner="$(kubectl get namespace "$TENANT" \
    -o jsonpath='{.metadata.labels.onboarded-by}')"

  [[ "$owner" == "onboard-tenant" ]] \
    || die "Namespace ownership verification failed for $TENANT"

  log "Namespace $TENANT is ready."
}
