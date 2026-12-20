# Architectures and pointer authentication

Distinguish the architecture of an inspected image from the ABI used by the calling process.

## Supported architectures

ABIBridge supports arm64 and arm64e. The minimum watchOS version is 27, where Xcode builds only arm64 by default.

## Inspect metadata independently of execution

MachOKit can recognize arm64e.x1 metadata without executing that architecture. Finding a symbol in an image or cache does not establish that its address can be invoked by the current process. Preserve the complete CPU subtype, including capability bits, when recording an image's identity.

The compiler selects authenticated call paths with `__has_feature(ptrauth_calls)`. Hardware PAC support alone does not establish an image's arm64e ABI. Pointer normalization supplies inspection evidence; invocation needs the matching ABI and authentication contract.

## Pointer authentication and memory access

Match the calling convention and authentication schema of the declaration you invoke. An authentication failure can terminate the process before Swift can report an error. Even a successful lookup cannot verify a private layout or a compiler-specific signature discriminator.

A successful read from a tagged allocation only confirms that particular access. It does not establish whether a device enforces bounds or detects use after free.

An imported function's pointer slot may be protected even when the page's maximum permissions include write access. Handle replacement failure for the actual slot. A successful write to separate storage tells you nothing about the permissions on the import page.

## Identify an arm64e.x1 slice

Xcode 27.0 and 27.3 produced these values for the compiler fixture and Swift trampoline.

| Target | CPU type | Raw CPU subtype | Indirect calls | Typed pointer arithmetic |
| --- | --- | --- | --- | --- |
| arm64 | `0x0100000c` | `0x00000000` | Unsigned | Ordinary addition |
| arm64e | `0x0100000c` | `0x80000002` | Authenticated | Ordinary addition |
| arm64e.x1 | `0x0100000c` | `0x8000000c` | Authenticated | `addpt` |

The arm64e.x1 target retains the authenticated-call convention in these fixtures and changes compiler-generated pointer arithmetic. Integer arithmetic on address values is not automatically equivalent to checked pointer arithmetic.

Xcode 27.0 and 27.2 full-package builds failed in `SwiftMergeGeneratedHeaders` with `Unsupported Swift architectures: arm64e.x1`. With [Custom Xcode Build Service custom-v0.2.5](https://github.com/lynns-lab/swift-build/releases/tag/custom-v0.2.5), both built and linked `ArchitectureProbe` and its dependencies while preserving raw subtype `0x8000000c` and generated Objective-C headers. Xcode 27.2 also produced arm64e/arm64e.x1 universal output. The arm64e.x1 build tested on iPhone Duo with iOS 27.3 used Xcode 27.3 with Custom Xcode Build Service 0.5.6. Compatibility with the bundled service remains unverified. See [#103](https://github.com/lynns-lab/ABIBridge/issues/103#issuecomment-5846529137) for settings and build evidence.

Follow Apple's [Enhanced Security guidance](https://developer.apple.com/documentation/xcode/enabling-enhanced-security-for-your-app) for `ENABLE_POINTER_AUTHENTICATION`, `ENABLE_HARDWARE_CHECKED_POINTER_ARITHMETIC_SLICE`, entitlements, and supported hardware. Align settings across dependencies and verify loaded slices and runtime checks on hardware. Simulator runs cannot validate these protections. Metadata parsing remains available at ABIBridge's existing deployment targets.
