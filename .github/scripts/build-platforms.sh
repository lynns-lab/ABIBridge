#!/bin/bash
set -euo pipefail

task_status=0
read -r -a task_platforms <<< "$ABI_DEVICE_PLATFORMS"
# Keep both SDK schemes uninstrumented so their dependencies can be reused.
for task_platform in "${task_platforms[@]}"; do
  task_settings=(CODE_SIGNING_ALLOWED=NO ENABLE_CODE_COVERAGE=NO)
  if [[ "$task_platform" == watchOS ]]; then
    # Older release revisions can still support arm64_32.
    task_watchos=$(xcrun swift package dump-package | jq -er '.platforms[] | select(.platformName == "watchos") | .version')
    task_settings+=("WATCHOS_DEPLOYMENT_TARGET=$task_watchos")
  fi
  echo "::group::Build $task_platform"
  if ! xcodebuild build -scheme ABIBridge \
    -destination "generic/platform=$task_platform" \
    -derivedDataPath "$RUNNER_TEMP/DerivedData" \
    "${task_settings[@]}"; then
    task_status=1
  fi
  if [[ "$task_platform" == iOS ]]; then
    if ! ABI_VALIDATION_BUILD_DIR="$RUNNER_TEMP/DerivedData" \
      bash scripts/build-device-validation.sh arm64 CODE_SIGNING_ALLOWED=NO; then
      task_status=1
    fi
  fi
  # Release targets can predate the optional SwiftUI product.
  if compgen -G 'Sources/ABIBridgeSwiftUI/*.swift' > /dev/null; then
    if ! xcodebuild build -scheme ABIBridgeSwiftUI \
      -destination "generic/platform=$task_platform" \
      -derivedDataPath "$RUNNER_TEMP/DerivedData" \
      "${task_settings[@]}"; then
      task_status=1
    fi
  fi
  echo "::endgroup::"
done
exit "$task_status"
