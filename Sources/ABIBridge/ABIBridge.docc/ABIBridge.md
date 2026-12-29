# ``ABIBridge``

Look up Swift, Objective-C, C, and C++ declarations by name and call them from Swift.

## Overview

Use ``ABIRuntime`` to resolve a declaration once and reuse its handle for subsequent calls. If you only need the symbol's address or containing image, start with <doc:SymbolLookup>.

To call native code, choose the declaration's language below. Match its calling convention, ownership, and isolation requirements before using `unsafeInvoke`.

## Topics

### Essentials

- <doc:SymbolsAndImages>
- <doc:Architectures>

### Calling native code

- <doc:CAndCXXCalls>
- <doc:ObjectiveCCalls>
- <doc:SwiftCalls>

### Values and memory

- <doc:ValuesAndMemory>

### Intercepting calls

- <doc:HooksAndReplacements>

### Native interfaces

- <doc:NativeInterfaces>
