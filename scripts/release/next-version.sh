#!/usr/bin/env bash
# Computes the next OrganTutor release tag.
#
# Usage:
#   next-version.sh prerelease [base]   # for example: v1.0.1-prerelease.1
#   next-version.sh latest [base]       # for example: v1.0.1
#
# Rules:
# - The stable tags are vMAJOR.MINOR.PATCH. They are the "latest" releases.
# - The test tags are vMAJOR.MINOR.PATCH-prerelease.N. They are the prereleases.
# - The patch number always goes up by one.
# - The optional base starts a new series, for example v1.1.0.
set -Eeuo pipefail

channel="${1:-}"
base="${2:-}"

if [[ "$channel" != "prerelease" && "$channel" != "latest" ]]; then
  echo "Usage: next-version.sh <prerelease|latest> [base]" >&2
  exit 2
fi

list_tags() {
  if git rev-parse --git-dir >/dev/null 2>&1; then
    git tag --list
  else
    git ls-remote --tags --refs origin 2>/dev/null | awk '{sub("refs/tags/", "", $2); print $2}'
  fi
}

stable_tags="$(list_tags | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true)"
prerelease_tags="$(list_tags | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+-prerelease\.[0-9]+$' || true)"

latest_stable="$(printf '%s\n' "$stable_tags" | sort -V | tail -n 1 || true)"

# The open series is a prerelease series that is newer than the last stable tag.
open_base=""
open_counter=0
if [[ -n "$prerelease_tags" ]]; then
  open_tag="$(printf '%s\n' "$prerelease_tags" | sort -V | tail -n 1)"
  open_base="${open_tag%-prerelease.*}"
  open_counter="${open_tag##*-prerelease.}"
fi

# A series is closed when its stable version is already published.
if [[ -n "$open_base" && -n "$latest_stable" ]]; then
  newest="$(printf '%s\n%s\n' "$open_base" "$latest_stable" | sort -V | tail -n 1)"
  if [[ "$newest" != "$open_base" || "$open_base" == "$latest_stable" ]]; then
    open_base=""
    open_counter=0
  fi
fi

if [[ -n "$base" ]]; then
  if ! [[ "$base" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "The base version must look like v1.1.0" >&2
    exit 2
  fi
  open_base="$base"
  open_counter=0
fi

if [[ -z "$open_base" ]]; then
  if [[ -z "$latest_stable" ]]; then
    open_base="v0.1.0"
  else
    major="${latest_stable#v}"
    major="${major%%.*}"
    rest="${latest_stable#v*.}"
    minor="${rest%%.*}"
    patch="${rest#*.}"
    patch="${patch%%-*}"
    open_base="v${major}.${minor}.$((patch + 1))"
  fi
fi

if [[ "$channel" == "latest" ]]; then
  echo "$open_base"
  exit 0
fi

echo "${open_base}-prerelease.$((open_counter + 1))"
