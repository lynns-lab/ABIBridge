#!/bin/bash
set -euo pipefail

# The hosted image can lag behind Xcode releases.
if [[ "$RUNNER_ENVIRONMENT" == self-hosted ]]; then
  DEVELOPER_DIR="$(xcode-select -p)"
else
  version=27.3
  if [[ ! -d "/Applications/Xcode_${version}.app/Contents/Developer" ]]; then
    echo "::notice::Xcode 27.3 is unavailable on this runner. Using 27.2."
    version=27.2
  fi
  DEVELOPER_DIR="/Applications/Xcode_${version}.app/Contents/Developer"
fi
export DEVELOPER_DIR
version="$(xcodebuild -version | awk '/^Xcode / { print $2 }')"
{
  echo "DEVELOPER_DIR=$DEVELOPER_DIR"
  echo "XCODE_VERSION=$version"
  echo "ABI_TEST_BUILD_DIR=$RUNNER_TEMP/DerivedData"
  echo "ABI_CONSUMER_BUILD_DIR=$RUNNER_TEMP/NativeConsumer"
} >> "$GITHUB_ENV"
xcodebuild -version
xcrun swift --version
