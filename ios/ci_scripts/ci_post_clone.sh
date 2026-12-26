#!/bin/bash
# Writes KawaNav.xcodeproj from project.yml for a build that goes to Apple. Xcode Cloud runs this by its name right
# after it has cloned the repository; the TestFlight workflow on GitHub and a Mac of your own use it too:
#   BUNDLE_ID=org.example.kawanav TEAM_ID=ABCDE12345 ios/ci_scripts/ci_post_clone.sh
# BUNDLE_ID and TEAM_ID default to what Xcode Cloud knows, BUILD to its build number.
set -euo pipefail
cd "$(dirname "$0")/.."

bundle=${BUNDLE_ID:-${CI_BUNDLE_ID:-}}
team=${TEAM_ID:-${CI_TEAM_ID:-}}
build=${BUILD:-${CI_BUILD_NUMBER:-}}
if [ -n "${CI_XCODE_CLOUD:-}" ] && [ -z "$bundle" ]; then
  echo "error: set the environment variable BUNDLE_ID in the Xcode Cloud workflow" >&2
  exit 1
fi

if command -v xcodegen > /dev/null; then
  xcodegen=xcodegen
else
  tools=$(mktemp -d)
  curl -sfL --retry 3 -m 120 -o "$tools/xcodegen.zip" \
    https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
  unzip -qo "$tools/xcodegen.zip" -d "$tools"
  xcodegen=$tools/xcodegen/bin/xcodegen
fi

# a copy of the spec beside it, so that project.yml stays as it is
spec=project-build.yml
trap 'rm -f "$spec"' EXIT
sed -e "${bundle:+s/APP_BUNDLE_ID: .*/APP_BUNDLE_ID: $bundle/}" \
    -e "${team:+s/DEVELOPMENT_TEAM: .*/DEVELOPMENT_TEAM: $team/}" \
    -e "${build:+s/CURRENT_PROJECT_VERSION: .*/CURRENT_PROJECT_VERSION: \"$build\"/}" project.yml > "$spec"
"$xcodegen" generate --spec "$spec"
