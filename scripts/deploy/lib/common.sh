#!/usr/bin/env bash
# Shared helpers for the OrganTutor production installer and updater.
# shellcheck shell=bash

APP_NAME="OrganTutor"
COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-organ-tutor}"
GITHUB_REPO_SLUG="${GITHUB_REPO_SLUG:-}"
RELEASE_CHANNEL="${RELEASE_CHANNEL:-latest}"
USE_LOCAL_BUILD="${USE_LOCAL_BUILD:-0}"
IMAGE_REGISTRY="${IMAGE_REGISTRY:-ghcr.io}"
DEFAULT_GITHUB_REPO="MASolutionExpert/OrganTutor"
COMPOSE_FILE_NAME="docker-compose.prod.yml"
DEPLOY_DIR="${DEPLOY_DIR:-/opt/organ-tutor}"
LOG_DIR="${LOG_DIR:-/var/log/organ-tutor}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/organ-tutor}"
ENV_FILE="${ENV_FILE:-$DEPLOY_DIR/.env.production}"
CREDENTIALS_FILE="${CREDENTIALS_FILE:-$DEPLOY_DIR/INITIAL-CREDENTIALS.txt}"
DRY_RUN="${DRY_RUN:-0}"
VERBOSE="${VERBOSE:-0}"
LOG_FILE=""
STEP_REPORT=""
STARTED_AT=""
SCRIPT_PATH="${SCRIPT_PATH:-}"
ORIGINAL_ARGS=("${ORIGINAL_ARGS[@]:-}")

now_utc() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

have() {
  command -v "$1" >/dev/null 2>&1
}

log_line() {
  local level="$1"
  shift
  printf '%s [%-5s] %s\n' "$(now_utc)" "$level" "$*" >&2
}

log_info() {
  log_line "INFO" "$@"
}

log_warn() {
  log_line "WARN" "$@"
}

log_error() {
  log_line "ERROR" "$@"
}

log_debug() {
  if [[ "$VERBOSE" == "1" ]]; then
    log_line "DEBUG" "$@"
  fi
}

log_cmd() {
  log_line "RUN" "$*"
}

log_init() {
  local mode="$1"
  mkdir -p "$LOG_DIR"
  chmod 750 "$LOG_DIR"
  LOG_FILE="$LOG_DIR/${mode}-$(date -u +%Y%m%dT%H%M%SZ).log"
  touch "$LOG_FILE"
  chmod 640 "$LOG_FILE"
  ln -sfn "$LOG_FILE" "$LOG_DIR/latest.log"
  STEP_REPORT="$LOG_DIR/.steps-${mode}-$$.tsv"
  : >"$STEP_REPORT"
  exec > >(tee -a "$LOG_FILE") 2>&1
  log_info "Log file: ${LOG_FILE}"
}

write_step_report() {
  local status="$1"
  local mode="$2"
  local report="$LOG_DIR/${mode}-$(date -u +%Y%m%dT%H%M%SZ)-report.json"
  {
    printf '{\n'
    printf '  "app": "OrganTutor",\n'
    printf '  "command": "%s",\n' "$mode"
    printf '  "status": "%s",\n' "$status"
    printf '  "startedAt": "%s",\n' "$STARTED_AT"
    printf '  "finishedAt": "%s",\n' "$(now_utc)"
    printf '  "logFile": "%s",\n' "$LOG_FILE"
    printf '  "steps": [\n'
    local first=1
    local name result duration
    while IFS=$'\t' read -r name result duration; do
      [[ -z "${name:-}" ]] && continue
      if [[ $first -eq 0 ]]; then
        printf ',\n'
      fi
      first=0
      printf '    {"name": "%s", "result": "%s", "seconds": %s}' "$name" "$result" "$duration"
    done <"$STEP_REPORT"
    printf '\n  ]\n}\n'
  } >"$report"
  chmod 640 "$report"
  log_info "Step report: ${report}"
}

write_failure_record() {
  local exit_code="$1"
  local command="$2"
  local line="$3"
  {
    printf '%s\tcommand=%s\tline=%s\texit=%s\tlog=%s\n' \
      "$(now_utc)" "${command//$'\t'/ }" "$line" "$exit_code" "$LOG_FILE"
  } >>"$LOG_DIR/failures.log"
  chmod 640 "$LOG_DIR/failures.log"
}

docker_diagnostics() {
  log_error "----- Container diagnostics -----"
  if have docker && [[ -f "$ENV_FILE" ]]; then
    compose ps 2>&1 | sed 's/^/[compose ps] /' || true
    compose logs --tail=40 api web caddy 2>&1 | sed 's/^/[compose logs] /' || true
  else
    log_error "Docker or the environment file is not available."
  fi
  log_error "----- End of diagnostics -----"
}

on_error() {
  local exit_code="$1"
  local line="$2"
  local command="$3"
  trap - ERR
  log_error "Installer stopped with exit code ${exit_code}."
  log_error "Failed command: ${command}"
  log_error "Location: ${BASH_SOURCE[0]}:${line} (function: ${FUNCNAME[1]:-main})"
  log_error "Call stack: ${FUNCNAME[*]:-main}"
  write_failure_record "$exit_code" "$command" "$line"
  docker_diagnostics
  exit "$exit_code"
}

run_step() {
  local name="$1"
  shift
  local start end result=0
  start=$(date +%s)
  log_info "STEP START: ${name}"
  if "$@"; then
    result=0
  else
    result=$?
  fi
  end=$(date +%s)
  local duration=$((end - start))
  if [[ $result -eq 0 ]]; then
    printf '%s\tOK\t%s\n' "$name" "$duration" >>"$STEP_REPORT"
    log_info "STEP DONE: ${name} (${duration}s)"
    return 0
  fi
  printf '%s\tFAIL\t%s\n' "$name" "$duration" >>"$STEP_REPORT"
  log_error "STEP FAILED: ${name} (exit ${result}, ${duration}s)"
  return "$result"
}

run() {
  log_cmd "$*"
  if [[ "$DRY_RUN" == "1" ]]; then
    return 0
  fi
  "$@"
}

run_sh() {
  log_cmd "sh -c $*"
  if [[ "$DRY_RUN" == "1" ]]; then
    return 0
  fi
  sh -c "$1"
}

compose() {
  docker compose \
    --project-name "$COMPOSE_PROJECT_NAME" \
    --project-directory "$DEPLOY_DIR" \
    --env-file "$ENV_FILE" \
    -f "$DEPLOY_DIR/$COMPOSE_FILE_NAME" \
    "$@"
}

env_get() {
  local key="$1"
  [[ -f "$ENV_FILE" ]] || return 0
  grep -m1 "^${key}=" "$ENV_FILE" | cut -d= -f2- || true
}

env_set() {
  local key="$1"
  local value="$2"
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: set ${key} in ${ENV_FILE}"
    return 0
  fi
  local tmp
  tmp="$(mktemp)"
  awk -v key="$key" -v value="$value" '
    BEGIN { found = 0 }
    $0 ~ "^" key "=" { print key "=" value; found = 1; next }
    { print }
    END { if (!found) print key "=" value }
  ' "$ENV_FILE" >"$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ENV_FILE"
}

gen_hex() {
  local length="${1:-32}"
  if have openssl; then
    openssl rand -hex "$length"
  else
    od -An -tx1 -N "$length" /dev/urandom | tr -d ' \n'
  fi
}

gen_password() {
  local length="${1:-24}"
  LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$length"
}

gen_base64() {
  local length="${1:-32}"
  if have openssl; then
    openssl rand -base64 "$length" | tr -d '\n'
  else
    head -c "$length" /dev/urandom | base64 | tr -d '\n'
  fi
}

mask_value() {
  local value="$1"
  local length=${#value}
  if [[ $length -le 6 ]]; then
    printf '******'
  else
    printf '%s...%s' "${value:0:3}" "${value: -2}"
  fi
}

wait_for() {
  local label="$1"
  local timeout="$2"
  shift 2
  local waited=0
  local interval=5
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: wait for ${label} (timeout ${timeout}s)."
    return 0
  fi
  log_info "Waiting for ${label} (timeout ${timeout}s)."
  while true; do
    if "$@" >/dev/null 2>&1; then
      log_info "${label} is ready after ${waited}s."
      return 0
    fi
    if ((waited >= timeout)); then
      log_error "${label} did not become ready within ${timeout}s."
      return 1
    fi
    sleep "$interval"
    waited=$((waited + interval))
    log_debug "${label} is not ready yet (${waited}s)."
  done
}

http_ok() {
  curl -fsS --max-time 15 -o /dev/null "$1"
}

resolve_repo_slug() {
  if [[ -n "$GITHUB_REPO_SLUG" ]]; then
    printf '%s\n' "$GITHUB_REPO_SLUG"
    return 0
  fi
  if [[ -n "${GITHUB_REPO:-}" && "$GITHUB_REPO" == */* ]]; then
    GITHUB_REPO_SLUG="$GITHUB_REPO"
    printf '%s\n' "$GITHUB_REPO_SLUG"
    return 0
  fi
  local remote host path owner name
  remote="$(git -C "$REPO_DIR" remote get-url origin 2>/dev/null || true)"
  if [[ -n "$remote" ]]; then
    remote="${remote%.git}"
    remote="${remote#*://}"
    remote="${remote##*@}"
    remote="${remote//:/}"
    host="${remote%%/*}"
    path="${remote#*/}"
    owner="$(printf '%s' "$path" | awk -F/ '{print $(NF-1)}')"
    name="$(printf '%s' "$path" | awk -F/ '{print $NF}')"
    if [[ "$host" == *.* && -n "$owner" && -n "$name" && "$owner" != "$name" ]]; then
      GITHUB_REPO_SLUG="${owner}/${name}"
      printf '%s\n' "$GITHUB_REPO_SLUG"
      return 0
    fi
  fi
  log_warn "The script cannot find the GitHub repository. It uses ${DEFAULT_GITHUB_REPO}."
  GITHUB_REPO_SLUG="$DEFAULT_GITHUB_REPO"
  printf '%s\n' "$GITHUB_REPO_SLUG"
}

github_release_tags() {
  local slug="$1"
  curl -fsS --max-time 20 -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${slug}/releases?per_page=100" 2>/dev/null |
    tr '{' '\n' | grep -o '"tag_name": *"[^"]*"' |
    sed 's/.*"tag_name": *"//; s/"$//' || true
}

latest_release_tag() {
  local slug="$1"
  local channel="$2"
  local tags
  tags="$(github_release_tags "$slug")"
  if [[ -z "$tags" ]]; then
    log_warn "The script cannot read the releases of ${slug}. It reads the tags of the repository."
    tags="$(git ls-remote --tags --refs "https://github.com/${slug}.git" 2>/dev/null |
      awk '{sub("refs/tags/", "", $2); print $2}' || true)"
  fi
  if [[ "$channel" == "prerelease" ]]; then
    printf '%s\n' "$tags" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+-prerelease\.[0-9]+$' |
      sort -V | tail -n 1 || true
  else
    printf '%s\n' "$tags" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' |
      sort -V | tail -n 1 || true
  fi
}

resolve_release_tag() {
  if [[ -n "$RELEASE" ]]; then
    log_info "The script uses the release ${RELEASE}."
    return 0
  fi
  local slug tag
  slug="$(resolve_repo_slug)"
  tag="$(latest_release_tag "$slug" "$RELEASE_CHANNEL")"
  if [[ -z "$tag" ]]; then
    log_error "There is no published ${RELEASE_CHANNEL} release in ${slug}."
    log_error "Publish a release first or use --release <tag>."
    return 1
  fi
  RELEASE="$tag"
  log_info "The script uses the release ${RELEASE} from ${slug}."
}

require_root() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    return 0
  fi
  if [[ "$DRY_RUN" == "1" ]]; then
    log_warn "Dry run: the root check is skipped."
    return 0
  fi
  if have sudo; then
    log_info "This command needs root rights. The script restarts with sudo."
    exec sudo -E bash "$SCRIPT_PATH" "${ORIGINAL_ARGS[@]}"
  fi
  log_error "This command needs root rights. Run it as root or use sudo."
  return 1
}

install_docker() {
  if have docker && docker compose version >/dev/null 2>&1; then
    log_info "Docker and Docker Compose are ready."
    return 0
  fi
  if [[ "$DRY_RUN" == "1" ]]; then
    log_info "DRY RUN: install Docker Engine and the Compose plugin."
    return 0
  fi
  log_info "Docker is missing. The script installs Docker Engine and the Compose plugin."
  export DEBIAN_FRONTEND=noninteractive
  if have apt-get; then
    apt-get update -y
    apt-get install -y ca-certificates curl gnupg openssl
    install -m 0755 -d /etc/apt/keyrings
    local os_id version_codename
    os_id="$(. /etc/os-release && echo "${ID:-ubuntu}")"
    version_codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
    curl -fsSL "https://download.docker.com/linux/${os_id}/gpg" -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
      "$(dpkg --print-architecture)" "$os_id" "$version_codename" >/etc/apt/sources.list.d/docker.list
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  elif have dnf; then
    dnf install -y dnf-plugins-core
    dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    dnf install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  elif have yum; then
    yum install -y yum-utils
    yum-config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  else
    log_error "This server has no supported package manager. Install Docker Engine and Docker Compose manually."
    return 1
  fi
  if have systemctl; then
    systemctl enable --now docker
  fi
  docker compose version
}
