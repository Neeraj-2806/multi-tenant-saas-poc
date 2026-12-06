#!/usr/bin/env bash
# lib/config.sh - every name and setting derived from $TENANT. Sourced after argument validation.
# Any value with ${VAR:-default} can be overridden from the environment.

: "${TENANT:?TENANT must be set}"
: "${ROOT:?ROOT must be set}"
SCHEMA="${TENANT//-/_}"
DB_USER="${SCHEMA}_user"
CACHE_USER="${SCHEMA}_cache_user"
DB_SECRET="${TENANT}-db-credentials"
CACHE_SECRET="dragonfly-cache-${TENANT}"
TARGET="$ROOT/gitops/tenants/$TENANT"

PG_NS="${PG_NS:-platform}"
PG_POD="${PG_POD:-platform-postgres-1}"
PG_DB="${PG_DB:-platform_db}"
PG_RW_SVC="${PG_RW_SVC:-platform-postgres-rw}"

DF_NS="${DF_NS:-dragonfly}"
DF_DEPLOY="${DF_DEPLOY:-dragonfly}"
DF_ACL_SECRET="${DF_ACL_SECRET:-dragonfly-acl}"
DF_ACL_KEY='dragonfly.acl'
DF_TEMPLATE_USER="${DF_TEMPLATE_USER:-tenant_b_cache_user}"   # existing line copied as the template
TEMPLATE_SCHEMA="${DF_TEMPLATE_USER%_cache_user}"

APPSET_NS="${APPSET_NS:-argocd}"
APPSET_NAME="${APPSET_NAME:-tenant-applications}"
IMAGE_TAG="${IMAGE_TAG:-nats-v1}"
FRONTEND_TAG="${FRONTEND_TAG:-local}"
GIT_BRANCH="${GIT_BRANCH:-main}"        # the branch the ApplicationSet tracks
BACKUP_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/onboard-tenant"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

DB_PASSWORD=""; CACHE_PASSWORD=""; BACKUP_FILE=""
