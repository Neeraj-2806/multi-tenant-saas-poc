
#!/usr/bin/env bash
# V2 config.sh
# Defines tenant-specific names, shared infrastructure settings,
# and GitOps request/deployment paths.

: "${TENANT:?TENANT must be set}"
: "${ROOT:?ROOT must be set}"

# Tenant-specific identifiers.
SCHEMA="${TENANT//-/_}"
DB_USER="${SCHEMA}_user"
CACHE_USER="${SCHEMA}_cache_user"

DB_SECRET="${TENANT}-db-credentials"
CACHE_SECRET="dragonfly-cache-${TENANT}"

# GitOps directories.
# TARGET is the registration request consumed by the V2 Workflow.
TARGET="$ROOT/gitops/tenant-requests/$TENANT"

# DEPLOY_TARGET is the directory watched by the Argo CD ApplicationSet.
# It should only be populated after successful infrastructure provisioning.
DEPLOY_TARGET="$ROOT/gitops/tenants/$TENANT"

# PostgreSQL configuration.
PG_NS="${PG_NS:-platform}"
PG_POD="${PG_POD:-platform-postgres-1}"
PG_DB="${PG_DB:-platform_db}"
PG_RW_SVC="${PG_RW_SVC:-platform-postgres-rw}"

# Dragonfly configuration.
DF_NS="${DF_NS:-dragonfly}"
DF_DEPLOY="${DF_DEPLOY:-dragonfly}"
DF_ACL_SECRET="${DF_ACL_SECRET:-dragonfly-acl}"
DF_ACL_KEY='dragonfly.acl'

DF_TEMPLATE_USER="${DF_TEMPLATE_USER:-tenant_b_cache_user}"
TEMPLATE_SCHEMA="${DF_TEMPLATE_USER%_cache_user}"

# Argo CD configuration.
APPSET_NS="${APPSET_NS:-argocd}"
APPSET_NAME="${APPSET_NAME:-tenant-applications}"

# Application image configuration.
IMAGE_TAG="${IMAGE_TAG:-nats-v1}"
FRONTEND_TAG="${FRONTEND_TAG:-local}"

# Git configuration.
GIT_BRANCH="${GIT_BRANCH:-main}"

# Dragonfly ACL backup location.
BACKUP_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/onboard-tenant"

# Temporary working directory.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Runtime credentials and backup variables.
DB_PASSWORD=""
CACHE_PASSWORD=""
BACKUP_FILE=""
