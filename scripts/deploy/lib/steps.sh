#!/usr/bin/env bash
# Step functions for the OrganTutor installer.
# shellcheck shell=bash

check_disk() {
  local path="$1"
  local available_kb
  available_kb="$(df -Pk "$path" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ -z "$available_kb" ]]; then
    log_warn "Cannot read the disk space of ${path}."
    return 0
  fi
  local available_gb=$((available_kb / 1024 / 1024))
  log_info "Disk space on ${path}: ${available_gb} GB free."
  if ((available_gb < 10)); then
    log_warn "The server has less than 10 GB free space on ${path}."
  fi
}

check_memory() {
  local total_kb
  total_kb="$(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
  local total_gb=$((total_kb / 1024 / 1024))
  log_info "Memory: ${total_gb} GB."
  if ((total_gb > 0 && total_gb < 2)); then
    log_warn "The server has less than 2 GB of memory. The build may fail."
  fi
}

check_ports() {
  local ports="80 443"
  local port
  for port in $ports; do
    if have ss && ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE ":${port}$"; then
      if have docker && compose ps -q caddy >/dev/null 2>&1 && [[ -n "$(compose ps -q caddy 2>/dev/null || true)" ]]; then
        log_info "Port ${port} is used by the OrganTutor proxy."
      else
        log_warn "Port ${port} is already in use by another program."
      fi
    fi
  done
}

check_dns() {
  local domain="${1:-$DOMAIN}"
  if [[ -z "$domain" ]]; then
    log_warn "No domain is set. The DNS check is skipped."
    return 0
  fi
  if [[ "$SKIP_DNS_CHECK" == "1" ]]; then
    log_warn "The DNS check is skipped."
    return 0
  fi
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: check the DNS record for ${domain}."
    return 0
  fi
  local domain_ip server_ip
  domain_ip="$(getent hosts "$domain" 2>/dev/null | awk '{print $1}' | head -1 || true)"
  server_ip="$(curl -fsS --max-time 10 https://api.ipify.org 2>/dev/null || true)"
  if [[ -z "$domain_ip" ]]; then
    log_warn "The domain ${domain} does not point to this server yet. Add the DNS record and run the update later."
    return 0
  fi
  if [[ -z "$server_ip" ]]; then
    log_warn "The server IP is not known. The DNS check is skipped."
    return 0
  fi
  if [[ "$domain_ip" != "$server_ip" ]]; then
    log_error "The domain ${domain} points to ${domain_ip}. This server has the IP ${server_ip}."
    log_error "Fix the DNS record or use --skip-dns-check."
    return 1
  fi
  log_info "The domain ${domain} points to this server."
}

step_preflight() {
  log_info "Checking the server."
  log_info "Server: $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")"
  log_info "Architecture: $(uname -m)"
  log_info "Deploy directory: ${DEPLOY_DIR}"
  check_disk "/"
  check_memory
  check_ports
  check_dns
  if ! have curl; then
    log_error "The script needs curl. Install it and run the command again."
    return 1
  fi
}

step_prepare_directories() {
  log_info "Creating the working directories."
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: create ${DEPLOY_DIR}, ${LOG_DIR}, and ${BACKUP_DIR}."
    return 0
  fi
  mkdir -p "$DEPLOY_DIR" "$LOG_DIR" "$BACKUP_DIR"
  chmod 750 "$DEPLOY_DIR" "$LOG_DIR" "$BACKUP_DIR"
  chmod 700 "$DEPLOY_DIR"
}

step_sync_code() {
  log_info "Copying the project files to ${DEPLOY_DIR}."
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: copy the project files."
    return 0
  fi
  tar -C "$REPO_DIR" \
    --exclude='.git' \
    --exclude='node_modules' \
    --exclude='.turbo' \
    --exclude='dist' \
    --exclude='build' \
    --exclude='.env' \
    --exclude='.env.production' \
    --exclude='logs' \
    -cf - . | tar -C "$DEPLOY_DIR" -xf -
  log_info "The project files are copied."
}

step_resolve_release() {
  log_info "Looking for the release to install."
  resolve_release_tag
}

step_write_environment() {
  local previous_release
  previous_release="$(env_get RELEASE)"
  if [[ -z "$RELEASE" ]]; then
    RELEASE="$(date -u +%Y%m%dT%H%M%SZ)"
  fi
  if [[ ! -f "$ENV_FILE" ]]; then
    log_info "The environment file does not exist. The script creates it."
    create_environment_file
  else
    log_info "The environment file exists. The script keeps the current secrets."
    if [[ -n "$DOMAIN" ]]; then
      env_set DOMAIN "$DOMAIN"
    fi
    if [[ -n "$ACME_EMAIL" ]]; then
      env_set ACME_EMAIL "$ACME_EMAIL"
    fi
    env_set PREVIOUS_RELEASE "$previous_release"
    env_set RELEASE "$RELEASE"
    refresh_image_names
    env_set IMAGE_REGISTRY "$IMAGE_REGISTRY"
    env_set API_IMAGE "$API_IMAGE"
    env_set WEB_IMAGE "$WEB_IMAGE"
    refresh_derived_values
  fi
  if [[ -n "$DOMAIN" ]]; then
    env_set DOMAIN "$DOMAIN"
  fi
  if [[ -n "$ACME_EMAIL" ]]; then
    env_set ACME_EMAIL "$ACME_EMAIL"
  fi
  refresh_derived_values
}

create_environment_file() {
  local postgres_password lms_password jwt_secret jwt_refresh_secret master_key analytics_secret
  local s3_access_key s3_secret_key seed_password
  postgres_password="$(gen_password 24)"
  lms_password="$(gen_password 24)"
  jwt_secret="$(gen_hex 32)"
  jwt_refresh_secret="$(gen_hex 32)"
  master_key="$(gen_base64 32)"
  analytics_secret="$(gen_base64 32)"
  s3_access_key="$(gen_password 20)"
  s3_secret_key="$(gen_password 40)"
  seed_password="${ADMIN_PASSWORD:-$(gen_password 16)}"
  local admin_email="${ADMIN_EMAIL:-admin@$(env_get DOMAIN)}"
  local email_from="no-reply@$(env_get DOMAIN)"
  refresh_image_names
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: create ${ENV_FILE} with new secrets."
    return 0
  fi
  umask 077
  cat >"$ENV_FILE" <<EOF
# OrganTutor production environment. The file is created by deploy.sh.
NODE_ENV=production
RELEASE=${RELEASE}
PREVIOUS_RELEASE=
IMAGE_REGISTRY=${IMAGE_REGISTRY}
API_IMAGE=${API_IMAGE}
WEB_IMAGE=${WEB_IMAGE}
DOMAIN=${DOMAIN}
ACME_EMAIL=${ACME_EMAIL}
CORS_ORIGIN=https://${DOMAIN}
SCORM_CONTENT_ORIGIN=https://${DOMAIN}
RESERVED_TENANT_SUBDOMAINS=
PORT=3000

POSTGRES_USER=postgres
POSTGRES_DB=organ_tutor
POSTGRES_PASSWORD=${postgres_password}
DATABASE_URL=postgres://postgres:${postgres_password}@db:5432/organ_tutor
MIGRATOR_DATABASE_URL=postgres://postgres:${postgres_password}@db:5432/organ_tutor
LMS_DATABASE_URL=postgres://lms_app_user:${lms_password}@db:5432/organ_tutor
SEED_APP_DB_PASSWORD=${lms_password}
SEED_MANAGE_DB_ROLE=true

REDIS_URL=redis://redis:6379
JWT_SECRET=${jwt_secret}
JWT_REFRESH_SECRET=${jwt_refresh_secret}
JWT_EXPIRATION_TIME=24h
MASTER_KEY=${master_key}
ANALYTICS_SECRET=${analytics_secret}

EMAIL_ADAPTER=smtp
SMTP_HOST=
SMTP_PORT=465
SMTP_USER=
SMTP_PASSWORD=
SMTP_EMAIL_FROM=${email_from}

S3_ENDPOINT=http://rustfs:9000
S3_REGION=us-east-1
S3_ACCESS_KEY_ID=${s3_access_key}
S3_SECRET_ACCESS_KEY=${s3_secret_key}
S3_BUCKET_NAME=organ-tutor-media
AWS_BUCKET_NAME=
AWS_REGION=
AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=

SEED_ADMIN_EMAIL=${admin_email}
SEED_ADMIN_PASSWORD=${seed_password}
LOG_LEVEL=info
WORKER_CONCURRENCY=5
EOF
  chmod 600 "$ENV_FILE"
  cat >"$CREDENTIALS_FILE" <<EOF
OrganTutor first admin account
URL: https://${DOMAIN}
Email: ${admin_email}
Password: ${seed_password}

Delete this file after the first login.
EOF
  chmod 600 "$CREDENTIALS_FILE"
  log_info "The environment file and the admin password file are created."
}

refresh_image_names() {
  local slug namespace
  slug="$(resolve_repo_slug)"
  namespace="${slug%%/*}"
  namespace="$(printf '%s' "$namespace" | tr '[:upper:]' '[:lower:]')"
  IMAGE_REGISTRY="${IMAGE_REGISTRY:-ghcr.io}"
  API_IMAGE="${IMAGE_REGISTRY}/${namespace}/organ-tutor-api"
  WEB_IMAGE="${IMAGE_REGISTRY}/${namespace}/organ-tutor-web"
}

refresh_derived_values() {
  local domain postgres_password postgres_user postgres_db lms_password
  domain="$(env_get DOMAIN)"
  postgres_user="$(env_get POSTGRES_USER)"
  postgres_db="$(env_get POSTGRES_DB)"
  postgres_password="$(env_get POSTGRES_PASSWORD)"
  lms_password="$(env_get SEED_APP_DB_PASSWORD)"
  if [[ -z "$postgres_user" ]]; then
    postgres_user="postgres"
  fi
  if [[ -z "$postgres_db" ]]; then
    postgres_db="organ_tutor"
  fi
  if [[ -n "$postgres_password" ]]; then
    env_set DATABASE_URL "postgres://${postgres_user}:${postgres_password}@db:5432/${postgres_db}"
    env_set MIGRATOR_DATABASE_URL "postgres://${postgres_user}:${postgres_password}@db:5432/${postgres_db}"
  fi
  if [[ -n "$lms_password" ]]; then
    env_set LMS_DATABASE_URL "postgres://lms_app_user:${lms_password}@db:5432/${postgres_db}"
  fi
  if [[ -n "$domain" ]]; then
    env_set CORS_ORIGIN "https://${domain}"
    env_set SCORM_CONTENT_ORIGIN "https://${domain}"
  fi
}

step_fetch_images() {
  if [[ "$USE_LOCAL_BUILD" == "1" ]]; then
    log_info "Building the API and web images on this server. This step takes several minutes."
    run compose build api web
    return 0
  fi
  log_info "Downloading the API and web images of the release ${RELEASE}."
  run compose pull api web
}

step_start_infrastructure() {
  log_info "Starting the database, Redis, and RustFS."
  run compose up -d db redis rustfs
}

service_healthy() {
  local service="$1"
  local container_id
  container_id="$(compose ps -q "$service" 2>/dev/null | head -1 || true)"
  if [[ -z "$container_id" ]]; then
    return 1
  fi
  local status
  status="$(docker inspect -f '{{.State.Health.Status}}' "$container_id" 2>/dev/null || echo none)"
  [[ "$status" == "healthy" ]]
}

step_wait_infrastructure() {
  wait_for "the database" 180 service_healthy db
  wait_for "Redis" 120 service_healthy redis
  wait_for "RustFS" 120 service_healthy rustfs
}

bucket_ready() {
  local container_id exit_code
  container_id="$(compose ps -aq bucket-init 2>/dev/null | head -1 || true)"
  if [[ -z "$container_id" ]]; then
    return 1
  fi
  exit_code="$(docker inspect -f '{{.State.ExitCode}}' "$container_id" 2>/dev/null || echo 1)"
  [[ "$exit_code" == "0" ]]
}

step_init_bucket() {
  log_info "Creating the media bucket."
  run compose up -d --no-deps bucket-init
  if ! wait_for "the media bucket" 120 bucket_ready; then
    compose logs --tail=50 bucket-init 2>&1 | sed 's/^/[bucket-init] /' || true
    return 1
  fi
}

step_migrate() {
  log_info "Running the database migrations."
  run compose run --rm --no-deps api migrate
}

seed_needed() {
  local rows
  rows="$(compose exec -T db psql -U "$(env_get POSTGRES_USER)" -d "$(env_get POSTGRES_DB)" -tAc "select count(*) from tenants" 2>/dev/null | tr -d '[:space:]' || true)"
  [[ -z "$rows" || "$rows" == "0" ]]
}

step_seed() {
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: seed the first tenant and admin user."
    return 0
  fi
  if ! seed_needed; then
    log_info "The database already has data. The script does not seed again."
    return 0
  fi
  log_info "Seeding the first tenant and admin user."
  local seed_password
  seed_password="$(env_get SEED_ADMIN_PASSWORD)"
  if [[ -z "$seed_password" ]]; then
    log_error "SEED_ADMIN_PASSWORD is missing in ${ENV_FILE}."
    return 1
  fi
  PASSWORD="$seed_password" compose run --rm --no-deps -e PASSWORD api seed-prod
  log_info "The first tenant and admin user are ready."
}

step_start_application() {
  log_info "Starting the API, web, and proxy containers."
  run compose up -d --no-build api web caddy
}

step_health_check() {
  wait_for "the API container" 180 service_healthy api
  wait_for "the web container" 120 service_healthy web
  local domain
  domain="$(env_get DOMAIN)"
  if [[ -n "$domain" ]]; then
    if ! wait_for "the public address https://${domain}" 180 https_ok; then
      log_error "The public address does not answer. Check the DNS record and the Caddy logs."
      return 1
    fi
  fi
}

https_ok() {
  http_ok "https://$(env_get DOMAIN)/api/healthcheck"
}

step_backup_database() {
  log_info "Creating a database backup in ${BACKUP_DIR}."
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: create the database backup."
    return 0
  fi
  mkdir -p "$BACKUP_DIR"
  chmod 700 "$BACKUP_DIR"
  local stamp backup_file
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  backup_file="$BACKUP_DIR/db-${stamp}.sql.gz"
  compose exec -T db pg_dump -U "$(env_get POSTGRES_USER)" -d "$(env_get POSTGRES_DB)" --no-owner --clean | gzip -9 >"$backup_file"
  chmod 600 "$backup_file"
  cp "$ENV_FILE" "$BACKUP_DIR/env-${stamp}.txt"
  chmod 600 "$BACKUP_DIR/env-${stamp}.txt"
  log_info "The backup file is ${backup_file}."
  find "$BACKUP_DIR" -maxdepth 1 -type f -name 'db-*.sql.gz' -printf '%T@ %p\n' 2>/dev/null |
    sort -rn | tail -n +15 | cut -d' ' -f2- | while read -r old_file; do
      rm -f "$old_file"
      log_info "The old backup ${old_file} is removed."
    done
}

step_rollback_release() {
  local previous_release
  previous_release="$(env_get PREVIOUS_RELEASE)"
  if [[ -z "$previous_release" ]]; then
    log_error "There is no previous release in ${ENV_FILE}."
    return 1
  fi
  log_info "The script goes back to the release ${previous_release}."
  env_set RELEASE "$previous_release"
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: start the release ${previous_release}."
    return 0
  fi
  compose pull api web >/dev/null 2>&1 || log_warn "The script cannot download the old images. It uses the local copies."
  compose up -d --no-build --no-deps api web
  log_info "The old release runs again."
  log_info "The database keeps the new data. Restore the backup file if you need the old data."
}

step_restart_application() {
  log_info "Restarting the application containers."
  run compose restart api web
}
