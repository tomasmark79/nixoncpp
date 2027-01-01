#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="$PROJECT_ROOT/VERSION"
SEMVER_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
CMD="${1:-patch}"

if [[ ! -f "$VERSION_FILE" ]]; then
  echo "Error: VERSION file not found at $VERSION_FILE" >&2
  exit 1
fi

OLD_VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
if [[ ! "$OLD_VERSION" =~ $SEMVER_RE ]]; then
  echo "Error: invalid version '$OLD_VERSION' in $VERSION_FILE (expected SemVer MAJOR.MINOR.PATCH)" >&2
  exit 1
fi

MAJOR="${BASH_REMATCH[1]}"
MINOR="${BASH_REMATCH[2]}"
PATCH="${BASH_REMATCH[3]}"

case "$CMD" in
  show)
    echo "$OLD_VERSION"
    exit 0
    ;;
  patch)
    PATCH=$((PATCH + 1))
    NEW_VERSION="${MAJOR}.${MINOR}.${PATCH}"
    ;;
  minor)
    MINOR=$((MINOR + 1))
    NEW_VERSION="${MAJOR}.${MINOR}.0"
    ;;
  major)
    MAJOR=$((MAJOR + 1))
    NEW_VERSION="${MAJOR}.0.0"
    ;;
  set)
    NEW_VERSION="${2:-}"
    if [[ ! "$NEW_VERSION" =~ $SEMVER_RE ]]; then
      echo "Usage: $0 set <MAJOR.MINOR.PATCH>" >&2
      exit 1
    fi
    ;;
  *)
    echo "Usage: $0 [show|patch|minor|major|set <MAJOR.MINOR.PATCH>]" >&2
    exit 1
    ;;
esac

printf '%s\n' "$NEW_VERSION" > "$VERSION_FILE"
echo "Version bumped: ${OLD_VERSION} -> ${NEW_VERSION}"
