#!/usr/bin/env bash
# onboard-tenant.sh - one-command tenant onboarding for the Minikube PoC.
#
# Usage:
#   ./scripts/onboard-tenant.sh tenant-c --check      # preflight only, changes nothing
#   ./scripts/onboard-tenant.sh tenant-c              # full onboarding
#   ./scripts/onboard-tenant.sh tenant-c --no-push    # stop after the local git commit
#
# Steps (each lives in its own file under provisioning/):
#   1 preflight   2 namespace   3 postgres   4 dragonfly   5 gitops (values, commit, push, verify)
# Nothing is registered in Git until everything the tenant needs already exists.
# Passwords live only in Kubernetes Secrets (and as a SHA-256 hash in the Dragonfly ACL Secret).
# NEVER run this script with "bash -x": it would print passwords.

set -euo pipefail
umask 077
case $- in *x*) echo "Refusing to run with xtrace: it would print passwords." >&2; exit 1 ;; esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

# ---------------------------------------------------------------- arguments
TENANT=""; CHECK_ONLY=0; PUSH=1
for arg in "$@"; do
  case "$arg" in
    --check)   CHECK_ONLY=1 ;;
    --no-push) PUSH=0 ;;
    -*)        die "Unknown option: $arg" ;;
    *)         TENANT="$arg" ;;
  esac
done

[[ "$TENANT" =~ ^tenant-[a-z0-9]{1,20}$ ]] \
  || die "Usage: $0 tenant-<name> [--check] [--no-push]   (lowercase letters/digits, max 20 after 'tenant-')"

# Existing tenants must never be (re)onboarded by this script.
RESERVED=" tenant-a tenant-b "
[[ "$RESERVED" != *" $TENANT "* ]] || die "$TENANT is an existing tenant. Refusing."

# ------------------------------------------------------------------ modules
source "$SCRIPT_DIR/lib/config.sh"
for module in preflight namespace postgres dragonfly gitops; do
  source "$SCRIPT_DIR/provisioning/$module.sh"
done

# --------------------------------------------------------------------- main
preflight
if [[ "$CHECK_ONLY" -eq 1 ]]; then
  log "--check: nothing was changed"
  exit 0
fi

ensure_namespace
provision_postgres
provision_dragonfly
generate_values
register_in_git
if [[ "$PUSH" -eq 1 ]]; then wait_and_verify; fi

cat <<SUMMARY

Onboarding steps finished for $TENANT.
  Namespace:      $TENANT
  DB schema/user: $SCHEMA / $DB_USER   (Secret $TENANT/$DB_SECRET)
  Cache user:     $CACHE_USER          (Secret $TENANT/$CACHE_SECRET)
  ACL backup:     ${BACKUP_FILE:-n/a}
Not verified by this script: the app UI and tenant-to-tenant cache/NATS isolation.
SUMMARY
