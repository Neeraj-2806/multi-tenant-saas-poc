#!/usr/bin/env bash
# provisioning/namespace.sh - tenant namespace (labelled so the script only ever resumes its own)
# Sourced by onboard-tenant.sh (do not run directly).

ensure_namespace() {
  log "Namespace $TENANT"
  kubectl create namespace "$TENANT" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl label namespace "$TENANT" onboarded-by=onboard-tenant --overwrite >/dev/null
}
