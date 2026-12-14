#!/usr/bin/env bash
# OrganTutor production installer and updater.
# It installs, updates, backs up, and rolls back the full stack with Docker Compose.
set -Eeuo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ORIGINAL_ARGS=("$@")
source "$REPO_DIR/scripts/deploy/lib/common.sh"
source "$REPO_DIR/scripts/deploy/lib/steps.sh"

trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

COMMAND=""
DOMAIN=""
ACME_EMAIL=""
RELEASE=""
ADMIN_EMAIL=""
ADMIN_PASSWORD=""
SKIP_BACKUP=0
SKIP_DNS_CHECK=0
FOLLOW_LOGS=1

usage() {
  cat <<'EOF'
OrganTutor production installer

Usage: ./deploy.sh <command> [options]

Commands:
  install     Install OrganTutor on this server
  update      Update the running installation to the current code
  status      Show the state of the installation
  logs        Show container logs
  backup      Create a database backup
  rollback    Go back to the previous release
  restart     Restart the application containers
  doctor      Check the server and the installation

Options:
  --domain <domain>       Domain name, for example app.example.com
  --email <email>         Email address for the TLS certificate
  --release <tag>         Release tag to install, for example v1.0.0
  --channel <channel>     Release channel: latest (default) or prerelease
  --repo <owner/name>     GitHub repository with the releases
  --build-local           Build the images on the server instead of downloading them
  --admin-email <email>   Email address for the first admin user
  --admin-password <pass> Password for the first admin user
  --skip-backup           Do not back up the database before an update
  --skip-dns-check        Do not check the domain against the server IP
  --no-follow             Do not follow the logs
  --dry-run               Show the steps without changing the server
  --verbose               Write the debug lines to the log
  --help                  Show this help

Examples:
  sudo ./deploy.sh install --domain app.example.com --email admin@example.com
  sudo ./deploy.sh update
  sudo ./deploy.sh update --channel prerelease
  sudo ./deploy.sh status
EOF
}

parse_args() {
  COMMAND="${1:-help}"
  if [[ $# -gt 0 ]]; then
    shift
  fi
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --domain) take_option_value "$1" "${2:-}" "${3:-}"; DOMAIN="$OPTION_VALUE"; shift 2 ;;
      --email) take_option_value "$1" "${2:-}" "${3:-}"; ACME_EMAIL="$OPTION_VALUE"; shift 2 ;;
      --release) take_option_value "$1" "${2:-}" "${3:-}"; RELEASE="$OPTION_VALUE"; shift 2 ;;
      --channel) take_option_value "$1" "${2:-}" "${3:-}"; RELEASE_CHANNEL="$OPTION_VALUE"; shift 2 ;;
      --repo) take_option_value "$1" "${2:-}" "${3:-}"; GITHUB_REPO_SLUG="$OPTION_VALUE"; shift 2 ;;
      --build-local) USE_LOCAL_BUILD=1; shift ;;
      --admin-email) take_option_value "$1" "${2:-}" "${3:-}"; ADMIN_EMAIL="$OPTION_VALUE"; shift 2 ;;
      --admin-password) take_option_value "$1" "${2:-}" "${3:-}"; ADMIN_PASSWORD="$OPTION_VALUE"; shift 2 ;;
      --skip-backup) SKIP_BACKUP=1; shift ;;
      --skip-dns-check) SKIP_DNS_CHECK=1; shift ;;
      --no-follow) FOLLOW_LOGS=0; shift ;;
      --dry-run) DRY_RUN=1; shift ;;
      --verbose) VERBOSE=1; shift ;;
      --help|-h) usage; exit 0 ;;
      *) log_error "Unknown option: $1"; usage; exit 1 ;;
    esac
  done
  validate_options
}

take_option_value() {
  local name="$1"
  local value="$2"
  local next="${3:-}"
  if [[ -z "$value" || "$value" == --* ]]; then
    log_error "The option ${name} needs a value."
    write_failure_record 1 "${name}" 0
    exit 1
  fi
  OPTION_VALUE="$value"
}

validate_options() {
  local status=0
  case "$COMMAND" in
    install|update|status|logs|backup|rollback|restart|doctor|help) ;;
    *)
      log_error "Unknown command: ${COMMAND}"
      usage
      exit 1
      ;;
  esac
  if [[ "$RELEASE_CHANNEL" != "latest" && "$RELEASE_CHANNEL" != "prerelease" ]]; then
    log_error "The release channel must be latest or prerelease."
    status=1
  fi
  if [[ -n "$RELEASE" && ! "$RELEASE" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([-.][A-Za-z0-9.]+)?$ ]]; then
    log_error "The release tag must look like v1.0.0."
    status=1
  fi
  if [[ -n "$GITHUB_REPO_SLUG" && ! "$GITHUB_REPO_SLUG" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    log_error "The repository must look like owner/name."
    status=1
  fi
  if [[ -n "$DOMAIN" && ! "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
    log_error "The domain is not a valid host name."
    status=1
  fi
  if [[ -n "$ACME_EMAIL" && ! "$ACME_EMAIL" == *@*.* ]]; then
    log_error "The email address is not valid."
    status=1
  fi
  if [[ -n "$ADMIN_EMAIL" && ! "$ADMIN_EMAIL" == *@*.* ]]; then
    log_error "The admin email address is not valid."
    status=1
  fi
  if [[ "$status" -ne 0 ]]; then
    exit 1
  fi
}

main() {
  parse_args "$@"
  require_root
  log_init "$COMMAND"
  STARTED_AT="$(now_utc)"
  log_info "OrganTutor ${COMMAND}. Dry run: ${DRY_RUN}."
  case "$COMMAND" in
    install) cmd_install ;;
    update) cmd_update ;;
    status) cmd_status ;;
    logs) cmd_logs ;;
    backup) cmd_backup ;;
    rollback) cmd_rollback ;;
    restart) cmd_restart ;;
    doctor) cmd_doctor ;;
    help) usage ;;
    *) log_error "Unknown command: ${COMMAND}"; usage; exit 1 ;;
  esac
}

cmd_install() {
  require_domain
  run_step "preflight" step_preflight
  run_step "docker" install_docker
  run_step "directories" step_prepare_directories
  run_step "sync-code" step_sync_code
  run_step "resolve-release" step_resolve_release
  run_step "environment" step_write_environment
  run_step "fetch-images" step_fetch_images
  run_step "start-infrastructure" step_start_infrastructure
  run_step "wait-infrastructure" step_wait_infrastructure
  run_step "storage-bucket" step_init_bucket
  run_step "database-migrate" step_migrate
  run_step "seed" step_seed
  run_step "start-application" step_start_application
  run_step "health-check" step_health_check
  write_summary "success"
}

cmd_update() {
  require_existing_install
  run_step "preflight" step_preflight
  run_step "sync-code" step_sync_code
  run_step "resolve-release" step_resolve_release
  if [[ "$SKIP_BACKUP" == "0" ]]; then
    run_step "backup-database" step_backup_database
  else
    log_warn "The database backup is skipped."
  fi
  run_step "environment" step_write_environment
  run_step "fetch-images" step_fetch_images
  run_step "start-infrastructure" step_start_infrastructure
  run_step "wait-infrastructure" step_wait_infrastructure
  run_step "database-migrate" step_migrate
  run_step "start-application" step_start_application
  if ! run_step "health-check" step_health_check; then
    log_error "The health check failed. The script goes back to the previous release."
    step_rollback_release || true
    write_step_report "failed" "$COMMAND"
    exit 1
  fi
  write_summary "success"
}

cmd_status() {
  log_info "Deploy directory: ${DEPLOY_DIR}"
  log_info "Release: $(env_get RELEASE)"
  log_info "Domain: $(env_get DOMAIN)"
  log_info "Log file: ${LOG_FILE}"
  if have docker && [[ -f "$ENV_FILE" ]]; then
    compose ps 2>&1 | sed 's/^/[compose ps] /' || true
  else
    log_warn "The installation is not ready on this server."
  fi
  write_step_report "success" "$COMMAND"
}

cmd_logs() {
  local services="${1:-api web caddy}"
  if have docker && [[ -f "$ENV_FILE" ]]; then
    if [[ "$FOLLOW_LOGS" == "1" ]]; then
      compose logs --tail=200 --follow $services
    else
      compose logs --tail=200 $services
    fi
  else
    log_error "The installation is not ready on this server."
  fi
  write_step_report "success" "$COMMAND"
}

cmd_backup() {
  require_existing_install
  run_step "backup-database" step_backup_database
  write_summary "success"
}

cmd_rollback() {
  require_existing_install
  run_step "rollback-release" step_rollback_release
  write_summary "success"
}

cmd_restart() {
  require_existing_install
  run_step "restart-application" step_restart_application
  run_step "health-check" step_health_check
  write_summary "success"
}

cmd_doctor() {
  log_info "Server: $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")"
  log_info "Docker: $(have docker && docker --version || echo 'not installed')"
  log_info "Compose: $(have docker && docker compose version 2>/dev/null || echo 'not installed')"
  log_info "Deploy directory: ${DEPLOY_DIR}"
  log_info "Log directory: ${LOG_DIR}"
  log_info "Domain: $(env_get DOMAIN)"
  log_info "Release: $(env_get RELEASE)"
  check_disk
  check_memory
  check_ports
  check_dns
  if have docker && [[ -f "$ENV_FILE" ]]; then
    compose ps 2>&1 | sed 's/^/[compose ps] /' || true
  fi
  write_step_report "success" "$COMMAND"
}

require_domain() {
  if [[ -z "$DOMAIN" ]]; then
    DOMAIN="$(env_get DOMAIN)"
  fi
  if [[ -z "$DOMAIN" ]]; then
    log_error "The domain is missing. Use --domain <domain>."
    exit 1
  fi
}

require_existing_install() {
  if [[ ! -f "$ENV_FILE" ]]; then
    log_error "OrganTutor is not installed here. Run: ./deploy.sh install --domain <domain>"
    exit 1
  fi
}

write_summary() {
  local status="$1"
  write_step_report "$status" "$COMMAND"
  {
    printf '%s\tcommand=%s\tstatus=%s\trelease=%s\tdomain=%s\tlog=%s\n' \
      "$(now_utc)" "$COMMAND" "$status" "$(env_get RELEASE)" "$(env_get DOMAIN)" "$LOG_FILE"
  } >>"$LOG_DIR/history.log"
  local domain admin_email
  domain="$(env_get DOMAIN)"
  domain="${domain:-$DOMAIN}"
  admin_email="$(env_get SEED_ADMIN_EMAIL)"
  log_info "OrganTutor is ready: https://${domain}"
  log_info "Admin email: ${admin_email}"
  log_info "Admin password file: ${CREDENTIALS_FILE}"
  log_info "Log file: ${LOG_FILE}"
}

main "$@"