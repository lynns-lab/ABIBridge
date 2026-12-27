#!/bin/bash
set -euo pipefail

# Release validation can target revisions from before the Runtime split.
if [[ "$TEST_PLATFORM" == ios ]]; then
    if [[ -d Sources/ABIBridgeRuntime ]]; then
        set -- --scheme ABIBridgeRuntime --skip-swiftui-build
    fi
    exec python3 "${CI_ROOT:-.}/scripts/test-simulators.py" --source-root "$PWD" --platforms iOS \
        --build-dir "$ABI_TEST_BUILD_DIR" --result-dir "$RUNNER_TEMP/SimulatorResults" "$@"
fi

case "$TEST_SUITE" in
    runtime)
        if [[ -d Sources/ABIBridgeRuntime ]]; then
            exec bash scripts/test-package.sh runtime
        fi
        exec xcodebuild test -scheme ABIBridge -destination 'platform=macOS,arch=arm64' \
            -derivedDataPath "$ABI_TEST_BUILD_DIR"
        ;;
    consumer)
        if [[ -d Sources/ABIBridgeRuntime ]]; then
            exec bash scripts/test-native-consumer.sh focused
        fi
        exec bash scripts/test-native-consumer.sh
        ;;
    api)
        # Optimize symbol lookup while keeping Debug testability and hooks.
        export ABI_TEST_PARALLEL_API=1
        exec bash scripts/test-package.sh api SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s
        ;;
    *) echo "Unknown test suite: $TEST_SUITE" >&2; exit 2 ;;
esac
