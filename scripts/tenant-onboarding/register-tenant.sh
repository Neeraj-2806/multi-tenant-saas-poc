
#!/usr/bin/env bash
# V2: Register a tenant request in Git.
# Does not provision Kubernetes, PostgreSQL, or Dragonfly.
# Git synchronization is handled by register_in_git() in provisioning/gitops.sh.

set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$ROOT/scripts/tenant-onboarding/lib/common.sh"

TENANT=""
PUSH=1
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    --no-push) PUSH=0 ;;
    --dry-run) DRY_RUN=1 ;;
    -*) die "Unknown option: $arg" ;;
    *) 
      [[ -z "$TENANT" ]] || die "Only one tenant name is allowed."
      TENANT="$arg"
      ;;
  esac
done

[[ "$TENANT" =~ ^tenant-[a-z0-9]{1,20}$ ]] \
  || die "Usage: $0 tenant-<name> [--dry-run] [--no-push]"

export TENANT ROOT

source "$ROOT/scripts/tenant-onboarding/lib/config.sh"

# V2 development branch.
GIT_BRANCH="argo-workflow-v2"

CURRENT_BRANCH="$(git -C "$ROOT" branch --show-current)"

[[ "$CURRENT_BRANCH" == "$GIT_BRANCH" ]] \
  || die "Expected branch $GIT_BRANCH, current branch is $CURRENT_BRANCH"

# Protect existing tracked changes.
git -C "$ROOT" diff --quiet \
  || die "Uncommitted tracked changes found."

git -C "$ROOT" diff --cached --quiet \
  || die "Staged changes found."

# Check the request directory, not the ApplicationSet deployment directory.
REQUEST_TARGET="$ROOT/gitops/tenant-requests/$TENANT"

[[ ! -e "$REQUEST_TARGET" ]] \
  || die "Tenant request already exists: $TENANT"

log "Preparing tenant registration request: $TENANT"

source "$ROOT/scripts/tenant-onboarding/provisioning/gitops.sh"

# Generate tenant registration files.
generate_values

if [[ "$DRY_RUN" -eq 1 ]]; then
  log "DRY RUN: tenant request files generated locally."
  log "No Git commit or push was performed."
  exit 0
fi

# Commit, synchronize with GitHub and push.
register_in_git

log "Tenant request $TENANT registered successfully."
log "Infrastructure provisioning will be handled by Argo Workflows."
