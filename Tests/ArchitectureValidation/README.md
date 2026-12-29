# Run the architecture probes

Use the [device build instructions](../../CONTRIBUTING.md#run-on-a-physical-device) to install the test host. Choose a mode in the app or pass `--probe <mode>` at launch. For example, `--probe swift-closures` writes its results to `Documents/architecture-swift-closures.json`.

Run each mode in a separate launch. Check the report for a completed run, the loaded CPU subtype, and whether the host compiled with pointer authentication. A start marker alone means the probe did not finish. Keep device identifiers and signing credentials out of shared reports.

To build the app and its dependencies for a specific architecture, run this command from the repository root. Replace `arm64e` with `arm64` or `arm64e.x1` as needed. For `arm64e.x1`, see the [Xcode build settings](https://github.com/lynns-lab/ABIBridge/issues/103#issuecomment-5846529137).

```sh
bash scripts/build-device-validation.sh arm64e \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates
```

## Objective-C and Swift checks

| Mode | What to check |
| --- | --- |
| `replacement` | Native method replacement and initialization |
| `hooks` | Swift callbacks and saved implementations after removal |
| `initializers` | Argument changes, initialization failure, and invalidation |
| `native-hooks` | C++ and Objective-C++ wrappers |
| `coordinated-hooks` | Registering and invalidating a group of hooks |
| `import-hooks` | Callback order and independent removal across Swift and C++ |

To compare Debug and Release on macOS, run these tests from the repository root.

```sh
xcodebuild test -scheme ABIBridge -destination 'platform=macOS,arch=arm64' \
  -only-testing:ABIBridgeTests/ObjectiveCReplacementTests
xcodebuild test -configuration Release -scheme ABIBridge \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:ABIBridgeTests/ObjectiveCReplacementTests
```

## Imported-function replacement probe

Run `import-replacement` to check the `getppid` import. A completed run can report either `replacement and captured predecessor passed` or `TPRO controls unavailable`. In the latter case the protected import must remain unchanged. The separate read-only control page must pass replacement and restoration in both cases.

To require real TPRO pages in the device host, build from the repository root with the supplied validation-only entitlements:

```sh
bash scripts/build-device-validation.sh arm64e \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates \
  CODE_SIGN_ENTITLEMENTS="$PWD/Tests/ArchitectureValidation/TPROValidation.entitlements"
```

These entitlements apply only to the test host. Run `import-replacement`, `virtual-replacement`, and `virtual-public` separately. Check the TPRO region flag in the import report.

For a comparison with legacy lazy binding, run from the repository root:

```sh
swift run --package-path Tests/ArchitectureValidation --scratch-path .build/architecture-validation -Xlinker -no_fixup_chains ArchitectureProbe import-replacement
```

The linker flag applies only to this comparison.
