#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "Usage: $0 <version> [build_number]"
  echo "Example: $0 1.1"
  exit 1
fi

NEW_VERSION="${1#v}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_YML="$ROOT_DIR/project.yml"
IOS_PROJECT_YML="$ROOT_DIR/iOS/project.yml"
VERSION_FILE="$ROOT_DIR/VERSION"

if ! [[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "Error: invalid version '$NEW_VERSION' (expected e.g. 1.0 or 1.0.1)"
  exit 1
fi

CURRENT_BUILD=$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"\([0-9]*\)".*/\1/p' "$PROJECT_YML" | head -n 1)
NEW_BUILD="${2:-$(( ${CURRENT_BUILD:-0} + 1 ))}"

printf '%s\n' "$NEW_VERSION" > "$VERSION_FILE"
sed -i '' "s/MARKETING_VERSION: \".*\"/MARKETING_VERSION: \"${NEW_VERSION}\"/" "$PROJECT_YML"
sed -i '' "s/CURRENT_PROJECT_VERSION: \".*\"/CURRENT_PROJECT_VERSION: \"${NEW_BUILD}\"/" "$PROJECT_YML"

if [ -f "$IOS_PROJECT_YML" ]; then
  sed -i '' "s/MARKETING_VERSION: \".*\"/MARKETING_VERSION: \"${NEW_VERSION}\"/" "$IOS_PROJECT_YML"
  sed -i '' "s/CURRENT_PROJECT_VERSION: \".*\"/CURRENT_PROJECT_VERSION: \"${NEW_BUILD}\"/" "$IOS_PROJECT_YML"
fi

if command -v xcodegen >/dev/null 2>&1; then
  (cd "$ROOT_DIR" && xcodegen generate)
  if [ -f "$IOS_PROJECT_YML" ]; then
    (cd "$ROOT_DIR/iOS" && xcodegen generate)
  fi
fi

echo "Updated macOS & iOS version to ${NEW_VERSION} (Build ${NEW_BUILD})"
echo "Next steps:"
echo "  git add VERSION project.yml iOS/project.yml && git commit -m \"chore(release): bump version to v${NEW_VERSION}\""
echo "  git tag v${NEW_VERSION} && git push origin main --tags"
