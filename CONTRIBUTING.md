# Contributing

Use an Apple silicon Mac with Xcode and Swift 6.4 or later. Create a topic branch and open your pull request against `main`. Run the commands below from the repository root unless a command changes directories.

## Select Xcode

To choose an installed version for your shell, set `DEVELOPER_DIR` and confirm the toolchain:

```sh
export DEVELOPER_DIR=/Applications/Xcode_27.3.app/Contents/Developer
xcodebuild -version
xcrun swift --version
```

Adjust the path if your local installation has a different name.

## Format Swift code

Use the formatter included with Xcode. The repository's `.swift-format` configures both formatting and linting with four-space indentation. Multiline argument lists use one argument per line.

```sh
xcrun swift format --in-place path/to/File.swift
xcrun swift format lint --strict path/to/File.swift
```

Format the Swift files you change before submitting a pull request. Unicode identifiers remain allowed for ABI fixtures, and explicit initializers are retained when they define access across module boundaries.

## Test a change

Start with the manifest and whitespace checks:

```sh
xcrun swift package dump-package
git diff --check
```

For code changes, run the package tests and the additional checks relevant to the code you changed. Documentation and workflow changes can use the checks in their respective sections below.

### Package tests

The package has separate schemes for runtime contracts, public API behavior, and local workloads:

```sh
bash scripts/test-package.sh runtime
bash scripts/test-package.sh api
bash scripts/test-package.sh local
```

`runtime` runs `ABIBridgeCoreTests` and `ABIBridgeRuntimeTests` under the `ABIBridgeRuntime` scheme. `api` runs `ABIBridgeTests` under `ABIBridge`. `local` runs hook benchmarks and closure handoff stress tests under `ABIBridgeLocal`. Use `all`, or omit the argument, to run all three schemes sequentially, including local workloads.

Each selection uses its own directory under `.build/package-tests`. Set `ABI_TEST_BUILD_DIR` to reuse another directory across sequential runs; do not share it between simultaneous builds. The script forwards extra arguments to `xcodebuild`.

The Runtime and public API schemes disable parallel tests because fixtures load and unload libraries in the process-wide image catalog. Individual tests still exercise concurrency. A suite's `serialized` trait does not isolate it from unrelated suites; see [Swift Testing parallelization](https://developer.apple.com/documentation/testing/parallelization).

To run the full public API suite in four independent processes:

```sh
ABI_TEST_PARALLEL_API=1 bash scripts/test-package.sh api
```

The helper builds once, then runs four complementary groups with `test-without-building`. Three groups name their suites and the fourth takes every other suite. Tests remain sequential within each process. Every group must finish successfully, and each saves a separate `.xcresult` bundle under the build directory's `Logs/Test`. This mode manages test filters and result paths; use the default mode when passing `-only-testing`, `-skip-testing`, or `-resultBundlePath`.

CI builds this suite optimized in the Debug configuration, because most of its time is symbol lookup in ABIBridge itself:

```sh
ABI_TEST_PARALLEL_API=1 bash scripts/test-package.sh api \
  SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s
```

The settings apply to every target, including the tests. CI's Runtime tests, consumer checks, and Simulator tests still run unoptimized; run this suite without the settings to cover it unoptimized too.

During development, select a single suite:

```sh
bash scripts/test-package.sh api \
  -only-testing:ABIBridgeTests/ManagedSwiftValueTests
```

For changes to value handling, ownership, or calling conventions, also run the affected suites with `-configuration Release ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`. The architecture settings prevent Xcode from also building unsupported x86_64 slices. The focused external consumer check below verifies native C linkage in Release.

### Swift mutation testing

The Swift mutation testing workflow uses [xcmutate 0.22.0](https://github.com/RyoHirota68/xcmutate/releases/tag/v0.22.0) to change one expression or statement at a time on the Swift lines a pull request changes. Findings are advisory. A failed build, failing baseline or runner error needs investigation before you can judge the tests.

| Profile | Sources | macOS scheme |
| --- | --- | --- |
| `runtime` | ABIBridgeRuntime | ABIBridgeRuntime |
| `api` | ABIBridge and ABIBridgeRuntime | ABIBridge |
| `swiftui` | ABIBridgeSwiftUI | ArchitectureValidation |

Check both reports for a Runtime change. A public API test can catch a mutation that the lower-level tests miss. `Survived` means the selected tests executed the change and still passed. `NotReached` means none reached it. Check whether a caller can observe the difference before adding a test. Pull requests and manual key or shard checks give each profile 45 minutes. The `pendingKeys` array in each `mutation.json` artifact lists unfinished mutations.

The coordinator submits automatic checks between 02:00 and 08:00 Japan time after all runners have been quiet for ten minutes. It runs one profile at a time and can repeat the rotation in the same window. A new build or test delays the next dispatch. xcmutate assigns each mutation to one of 256 shards by its stable key.

To repeat a finding on GitHub, select **Actions → Swift mutation testing → Run workflow**, choose the branch and profile, and paste the mutation key or shard (for example, `42/256`) into **scope**. Leave it blank for the shard selected by the run's original UTC date. Use the same profile and key before and after adding a test. The unmodified code should pass and the mutation should change to `Killed`.

Choose `idle` as the scope to continue automatic checks on the selected branch. Each profile uses its last successful scheduled or idle report. It retries the remaining keys that still exist, then advances one shard per dispatch. An idle run has a 20-minute budget. If the last report expired, the next run warns and starts at shard 1. Manual keys and explicit shards do not advance this rotation.

To repeat a finding locally, install the linked release and copy the key from the report.

```sh
xcmutate run --profile runtime --only '<key>'
```

To examine a file locally, use `xcmutate list --keys Sources/ABIBridgeRuntime/SwiftFormalSyntax.swift`. The profiles use separate test processes for each mutation because fixtures load and unload libraries. The `api` profile uses the same optimization settings as CI.

#### Manage automatic mutation checks

An administrator can open **Runners → Idle Jobs** on the [XcodeHomeCloud coordinator](https://github.com/lynns-lab/XcodeHomeCloud/blob/main/Documentation/NativeHost.md#run-workflows-during-quiet-hours). Select this public repository and register `mutations.yml` on `main` three times with these inputs, in order.

```jsonl
{"scope":"idle","profile":"api"}
{"scope":"idle","profile":"runtime"}
{"scope":"idle","profile":"swiftui"}
```

Turn on **Run workflows when all runners are quiet**, set the window to 02:00–08:00 JST and the quiet period to 10 minutes, then choose **Save**. Check `xcode-runner host github idle-jobs` for the current run and last result. In **Actions**, compare two successful **Idle mutations** runs for the same profile. The later report should cover the earlier report's remaining keys or the next shard. After shard 256 the rotation returns to 1.

To return to the daily check, remove these three registrations. If the list is now empty, turn off **Run workflows when all runners are quiet**. Save the schedule and let any current run finish. Restore the following trigger under `on` in `.github/workflows/mutations.yml` on the default branch. GitHub will request all three profiles at 18:23 UTC each day. This trigger runs independently of pool activity.

```yaml
  schedule:
    - cron: '23 18 * * *'
```

### Conformance matrix

`ConformanceMatrixTests` compiles one provider module per build variant and compares each ABIBridge call with a compiled native call of the same declaration. Variants combine library evolution, optimization, and stripped local symbols, which leave library-evolution class members with only their dispatch thunks and method descriptors. CI runs three variants; run all six locally with:

```sh
TEST_RUNNER_ABI_CONFORMANCE_VARIANTS=all bash scripts/test-package.sh api \
  -only-testing:ABIBridgeTests/ConformanceMatrixTests
```

A cell that does not pass yet is recorded as a known issue that names the issue expected to fix it. When a change makes such a cell pass, the test fails until the expectation is removed. Add a case to `Tests/ABIBridgeTests/Conformance/ConformanceCases.swift` when adding support for a declaration or value kind.

### Native consumers and ABI checks

When changing native headers, symbol lookup, call marshalling, or hooks, run the external consumer suite:

```sh
bash scripts/test-native-consumer.sh
```

This builds C, C++, Objective-C++, and Swift clients of the public product. It also runs the Swift compiler probes, which inspect generated code for argument passing, results, ownership, and pointer authentication across architectures. To run only the probes, use `bash scripts/test-codegen.sh`; it runs all of them and then lists the ones that failed. The tuple-result probe also builds a small consumer, in the directory that `ABI_CONSUMER_BUILD_DIR` selects, to compare ABIBridge's own placement of tuple results with the compiler's.

Inferred struct and enum conventions depend on a checked-in list of the SDK's `@frozen @_addressableForDependencies` declarations. When a new SDK adds one, `scripts/check-inferred-swift-value-codegen.py` fails until you regenerate the list with the SDKs used by CI:

```sh
python3 scripts/generate-swift-self-addressable-types.py \
  --developer-dir /Applications/Xcode_27.3.app/Contents/Developer
```

For the subset used by CI, run `bash scripts/test-native-consumer.sh focused` and `bash scripts/test-codegen.sh`. The focused mode checks external headers, optimized C linkage, and compiler-sensitive Swift entry points. `bash scripts/test-native-consumer.sh swiftui` runs the public SwiftUI consumer and its contract check. Set `ABI_CONSUMER_BUILD_DIR` to choose a separate build directory for another toolchain.

Run the architecture fixtures and the trampoline comparison when changing ABI handling:

```sh
(
  cd Tests/ArchitectureValidation
  xcodebuild test -scheme ArchitectureValidation-Package \
    -destination 'platform=macOS,arch=arm64'
)
python3 scripts/check-architecture-codegen.py
```

The comparison checks arm64 and arm64e by default and writes its output to `.build/architecture-codegen`. With Xcode 27, add `--architectures arm64 arm64e arm64e.x1` to include the newer ABI. Compiler probes check generated code; execution on matching hardware requires a separate device run.

### iOS Simulator and platform builds

Run the lower runtime contracts on an installed iOS Simulator runtime:

```sh
python3 scripts/test-simulators.py --platforms iOS \
  --scheme ABIBridgeRuntime --skip-swiftui-build
```

The helper creates a dedicated device, runs tests without parallel destination clones, and deletes the device afterward. Omitting `--scheme` selects the public `ABIBridge` suite; omitting `--skip-swiftui-build` also builds `ABIBridgeSwiftUI`. It prefers a runtime matching the selected Xcode SDK and saves builds in `.build/simulator-tests` and results in `.build/simulator-results`. Tests that compile temporary libraries on the host run only on macOS.

The helper keeps test logs and `.xcresult` bundles but skips verbose failure diagnostics, such as sysdiagnose, to avoid long delays after a failed test. Add `--collect-test-diagnostics on-failure` when reproducing a failure that needs those diagnostics.

Use `--platforms iOS tvOS` to choose another combination. Omitting `--platforms` runs all four Simulator platforms sequentially; CI selects only iOS.

For SDK or platform changes, build the affected device target:

```sh
xcodebuild build -scheme ABIBridge \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO
```

Replace `iOS` with `visionOS`, `watchOS`, or `tvOS` as needed. For watchOS, add `WATCHOS_DEPLOYMENT_TARGET=27.0` so dependencies use the supported deployment range. Repeat with `-scheme ABIBridgeSwiftUI` when changing the optional SwiftUI product.

### Workflow checks

Check changes to workflows or their Python helpers without creating GitHub resources:

```sh
python3 .github/scripts/test_select_suites.py
python3 -m unittest discover -s scripts -p 'test_*.py' -v
actionlint -ignore '^label "xcode-27" is unknown\.'
```

Older `actionlint` versions do not recognize GitHub's [official `xcode-27` runner](https://docs.github.com/en/actions/reference/runners/github-hosted-runners). The command ignores that specific warning and still checks other runner labels.

## Find the relevant fixtures

| Location | Purpose |
| --- | --- |
| [Tests/ABIBridgeCoreTests](Tests/ABIBridgeCoreTests) and [Tests/ABIBridgeRuntimeTests](Tests/ABIBridgeRuntimeTests) | Environment-dependent native and Swift runtime contracts |
| [Tests/ABIBridgeLocalTests](Tests/ABIBridgeLocalTests) | Local hook benchmarks and closure stress |
| [Tests/ABIBridgeTests](Tests/ABIBridgeTests) | Package tests organized by API and behavior |
| [Tests/NativeConsumer](Tests/NativeConsumer) | External clients that import and link the public product |
| [Tests/ManagedSwiftFixtures](Tests/ManagedSwiftFixtures) and [Tests/ManagedSwiftAdapters](Tests/ManagedSwiftAdapters) | Separately compiled Swift types and adapters, including library-evolution boundaries |
| [Tests/ArchitectureValidation](Tests/ArchitectureValidation/README.md) | Running device probes and reading their reports |
| [scripts](scripts) | Compiler probes, build helpers, and automation |

## Run on a physical device

Open `ABIBridge.xcworkspace`, select `ArchitectureTestHost`, choose your development team and a connected iOS device, then run. The host uses Release by default. Choose a probe in the app, or add `--probe swift-callback` under **Edit Scheme → Run → Arguments** to select one at launch.

For a specific architecture, use the helper so the setting applies to the app and every package dependency:

```sh
bash scripts/build-device-validation.sh arm64e \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates
```

The helper accepts `arm64`, `arm64e`, and `arm64e.x1`, followed by extra `xcodebuild` options. For arm64e.x1, use Xcode 27 or later and consult the [recorded build-service requirements](https://github.com/lynns-lab/ABIBridge/issues/103#issuecomment-5846529137).

Set `ABI_VALIDATION_CONFIGURATION=Debug` for a diagnostic build. For compilation without signing, pass `CODE_SIGNING_ALLOWED=NO`. Default products are under `.build/device-validation/<architecture>/Build/Products/Release-iphoneos`.

Run probes in separate launches. Each writes `Documents/architecture-<mode>.json`, shareable from the result view. A start marker alone means the probe did not finish. Report protected-memory refusal separately from successful mutation.

The hidden `tamper` probe corrupts a pointer signature. Run it separately after `native` passes with `pacCompiled: true` in the same build, then confirm the expected authentication failure in the crash report. See the [architecture validation guide](Tests/ArchitectureValidation/README.md) for probe instructions. Keep credentials, provisioning profiles, and device identifiers out of the repository.

## Update documentation

Describe public API contracts in DocC comments and longer guides in the relevant module's DocC catalog. Keep the README focused on installation and quick-start examples. Write prose without manual line wrapping.

Keep module landing pages brief. Place guides and top-level symbols in the feature collections linked from `ABIBridge.md`; Swift values and callbacks belong in `SwiftValues` under `SwiftCalls`. Use `Topics` for the hierarchy and inline or `See Also` links for related features. Preserve article filenames so published URLs remain stable.

Give shared concepts one main explanation and link to it from related guides. Each API comment should still state the conditions needed to use that API directly, including ownership, lifetime, isolation, and failure behavior.

Build the static site locally:

```sh
bash scripts/build-documentation.sh
```

The script merges both module catalogs into `.build/documentation` and treats their DocC warnings as errors; dependency warnings remain separate. Optional arguments select the output directory and hosting base path.

## Measure performance

Run the Release benchmarks without other builds or tests competing for resources:

```sh
bash scripts/benchmark-runtime.sh calls
bash scripts/benchmark-runtime.sh calls 200000
bash scripts/benchmark-runtime.sh search
bash scripts/benchmark-runtime.sh extensions
bash scripts/benchmark-runtime.sh hooks
```

`calls` measures prepared native calls, a returned Swift closure and callbacks, including pointer and runtime-described C arguments, Objective-C structures and objects, and owned Swift strings. Its optional second argument sets the iteration count; fresh-callback creation remains capped at 10,000 iterations. `search` measures lookup, demangling, and pointer discovery over generated fixtures. It also resolves batches of 2 and 32 declarations from a retained image, reporting the first batch on a fresh runtime and repeated batches on that runtime. The benchmark compares every address with `dlsym`. `extensions` searches all loaded images for Swift extension getters on `NSObject`, measuring a fresh runtime, another member of the same type, and repeated lookup separately. Each sample starts with empty runtime indexes; operating-system caches are not reset. `hooks` measures Objective-C managed hooks and replacement entries through the local test scheme. Record Xcode, machine, configuration, and workload with the results. These benchmarks do not establish application latency or physical-device performance.

## Submit a pull request

Keep each pull request independently buildable and link its issue. Explain the behavior changed, the relevant validation, and any runtime behavior you have not verified. For ABI changes, distinguish compiler-probe results, Simulator tests, and physical-device execution.
