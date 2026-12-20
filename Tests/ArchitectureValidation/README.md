# Run the architecture probes

Use the [device build instructions](../../CONTRIBUTING.md#run-on-a-physical-device) to install the test host. Choose a mode in the app or pass `--probe <mode>` at launch. For example, `--probe swift-closures` writes its results to `Documents/architecture-swift-closures.json`.

Run each mode in a separate launch. Check the report for a completed run, the loaded CPU subtype, and whether the host compiled with pointer authentication. A start marker alone means the probe did not finish. Keep device identifiers and signing credentials out of shared reports.

## Objective-C and Swift checks

Run the root replacement tests in both configurations. The Release run retains normal optimized package visibility; it does not enable testability to expose private symbols.

```sh
xcodebuild test -scheme ABIBridge -destination 'platform=macOS,arch=arm64' \
  -only-testing:ABIBridgeTests/ObjectiveCReplacementTests
xcodebuild test -configuration Release -scheme ABIBridge \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:ABIBridgeTests/ObjectiveCReplacementTests
```

Coverage includes narrow signed results, standard structures, mixed register/stack arguments, class/object/block values, retained results, conversion failures, main-thread/background entry, concurrent invocations, in-flight invalidation, saved IMPs, and same/nil/replacement initializer results. Benchmarks print direct/callback/inactive timings for scalar, structure, and object paths without imposing machine-specific timing assertions. Allocation profiling should compare the same configuration and iteration count; process startup and one-time preparation are not per-call costs.

For device execution, invoke `runArchitectureValidation(mode: "replacement")` in `ArchitectureTestHost`. The native fixture checks authenticated IMP installation, scalar dispatch, capture release, cached calls after owner release, and consuming/nil initialization. This mode tests the transport. Use `hooks` for device execution of the public typed Swift frontend, and root package Simulator tests for its broader coverage.

The `hooks` mode exercises the public typed Swift frontend in a signed host: two callbacks enter Objective-C dispatch, a saved implementation follows removal, and the saved entry remains callable after both tokens are invalidated. Run this separately from `replacement`, which checks the lower-level transport and initializer boundary.

The `initializers` mode uses the public initializer hook with a compiler-authored Objective-C factory. It checks transformed arguments, mutation of the actual initialized object, nil results, and pass-through after invalidation.

The `native-hooks` mode runs the public C++/Objective-C++ wrappers on the signed host, including saved authenticated IMPs and dedicated initializer phases.

The `coordinated-hooks` mode checks public Swift/C++ request arrays, ordinary and initializer registration, preflight failure details, and logical invalidation.

The `import-hooks` mode registers typed Swift and C++ callbacks on a compiler-created mutable import pointer. It checks cross-language order, the captured predecessor and independent logical invalidation, then verifies asynchronous monitor application to that loaded image and pass-through after invalidation. Its volatile pointer read deliberately preserves import dispatch under optimization; direct/devirtualized calls remain outside this mechanism. Subsequent-load monitoring and constructor cancellation are covered by the isolated macOS native consumers.

## Imported-function replacement probe

The `import-replacement` mode locates its own compiled `getppid` import with MachOKit, retaining the original chained-fixup metadata from the matching executable file. It checks a compiled replacement, invocation of the captured predecessor, restoration of the original pointer bits, and preservation of current/maximum page protections. A separate allocated read-only page exercises address-diversified pointer signing when compiled for arm64e. These fixture-only routines are not a public rebinding API.

TPRO-protected imports can reject `vm_protect` even when their maximum protection includes WRITE. The current backend uses thread-scoped TPRO writes when the supported controls are available. The report distinguishes `replacement and captured predecessor passed` from `TPRO controls unavailable`; the latter requires the observed TPRO flag and `KERN_NOT_SUPPORTED`, with the original state unchanged. A completed probe does not necessarily mean its import was writable. The allocated control must actually complete replacement and restoration.

To require real TPRO pages in the device host, build from the repository root with the supplied validation-only entitlements:

```sh
bash scripts/build-device-validation.sh arm64e \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates \
  CODE_SIGN_ENTITLEMENTS="$PWD/Tests/ArchitectureValidation/TPROValidation.entitlements"
```

The entitlement file opts the host into read-only platform memory. It is used only when explicitly supplied to the build; it does not change a package consumer's signing settings. Run `import-replacement`, `virtual-replacement`, and `virtual-public` separately. A TPRO import success report includes the TPRO region flag and verifies unchanged VM protections, competing-pointer handling, and the caller's full register state, including calls made with writes already enabled.

For a comparison with legacy lazy binding, run from the repository root:

```sh
swift run --package-path Tests/ArchitectureValidation --scratch-path .build/architecture-validation -Xlinker -no_fixup_chains ArchitectureProbe import-replacement
```

The linker flag changes only the comparison fixture. Report device and macOS results separately.
