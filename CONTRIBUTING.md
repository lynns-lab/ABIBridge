# Contributing to ABIBridge

## Report a bug

[Open an issue](https://github.com/lynns-lab/ABIBridge/issues) with a small example, the result you expected, and what happened instead. If lookup or invocation fails, include the native declaration and the corresponding ABIBridge request.

Include the ABIBridge version or commit, Xcode and OS versions, and the architecture. Mention whether you ran on a Mac, in Simulator, or on a device.

## Build and test

Use an Apple silicon Mac with Xcode and Swift 6.4 or later. Run commands from the repository root.

Use `-only-testing` to run a single suite while you work. This example checks Swift symbol lookup.

```sh
bash scripts/test-package.sh runtime -only-testing:ABIBridgeRuntimeTests/SwiftSymbolIndexTests
```

Before submitting code, run `bash scripts/test-package.sh` to build and test all three schemes.

| What to test | Command |
| --- | --- |
| Core and runtime behavior | `bash scripts/test-package.sh runtime` |
| Public API | `bash scripts/test-package.sh api` |
| Hook benchmarks and closure stress tests | `bash scripts/test-package.sh local` |

For iOS Simulator, run `python3 scripts/test-simulators.py --platforms iOS`. Add `--scheme ABIBridgeRuntime` for the runtime tests.

### ABI changes

When adding support for a declaration or value type, add a case to [ConformanceCases.swift](Tests/ABIBridgeTests/Conformance/ConformanceCases.swift). The test compares the ABIBridge call with a native call compiled from the same declaration.

For changes to value handling, ownership, or calling conventions, rerun the affected suites with `-configuration Release ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`.

Run `bash scripts/test-native-consumer.sh` if you changed native headers, symbol lookup, argument passing, or hooks. It tests C, C++, Objective-C++, and Swift clients and checks the compiler's calling conventions.

Run the architecture fixtures and compare the trampolines with compiler output.

```sh
(
  cd Tests/ArchitectureValidation
  xcodebuild test -scheme ArchitectureValidation-Package \
    -destination 'platform=macOS,arch=arm64'
)
python3 scripts/check-architecture-codegen.py
```

### Run on a physical device

Open `ABIBridge.xcworkspace`, select `ArchitectureTestHost`, choose your development team and a connected iOS device, then run the app. See the [architecture probes](Tests/ArchitectureValidation/README.md) to choose a test and interpret its results.

## Update documentation

Document public API contracts in DocC comments and longer examples in the module's DocC catalog. Write prose without manual line breaks and keep article filenames stable to preserve published links. Run `bash scripts/build-documentation.sh` to build the site in `.build/documentation`.

## Submit a pull request

Format and lint the Swift files you changed.

```sh
xcrun swift format --in-place path/to/File.swift
xcrun swift format lint --strict path/to/File.swift
```

Check the package manifest with `xcrun swift package dump-package` and whitespace with `git diff --check`.

Open a pull request from your branch against `main` and link the related issue. Keep each pull request independently buildable. Describe what changed, how you tested it, and what you couldn't verify. For ABI changes, report compiler checks, Simulator tests, and device runs separately.
