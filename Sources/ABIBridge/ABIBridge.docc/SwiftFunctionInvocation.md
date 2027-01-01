# Calling concrete Swift functions

Resolve a Swift function by source-level name and invoke it with ordinary Swift values.

## Resolve and call

For an already-loaded module defining `func decorate(_ value: String) -> String`:

```swift
let decorate = try ABIRuntime.shared.resolveAndWait(.swift(.function(
    "Example.decorate(_:)",
    as: ((String) -> String).self
)))
let message = try unsafe decorate.unsafeInvoke("Hello")
```

Start with a name and its argument labels. For `Example.combine(_:suffix:)`, supply a function type with two parameters. The runtime matches both the parameter types and the result type.

If multiple overloads match at the same lookup level, supply a complete demangled declaration. An exported definition takes precedence over a match found only in the shared cache's local symbols. See <doc:SymbolLookup>.

For a label-only name, a class argument can be a subclass of the native parameter's class, including when that parameter is `Optional`, and a class result can be requested as a superclass or `AnyObject`, also wrapped in `Optional`. These conversions apply only to the call's own arguments and result, not to `inout` values, tuple fields, or closure signatures. A handle selected through such a conversion cannot install hooks, because a hook would have to pass values back as the native types.

An explicit scope can load the selected image. To search only loaded images, pass `loading: .loadedOnly`. See <doc:ImageLoading>.

### Use a wrapper with a complete declaration

Use a complete name such as `Example.decorate(Swift.String) -> Swift.String` when a Swift wrapper has a different name from the native type. Lookup selects the declaration by spelling and checks how the wrapper passes each argument and result.

| Native declaration | Compatible representation | Reason |
| --- | --- | --- |
| `Swift.Int32` | `UInt32` | Both use the same integer register layout. |
| A class | `AnyObject` | Both pass an object reference. |
| `(Swift.Double, Swift.Double)` on arm64 and arm64e, `(Swift.Float, Swift.Float)` on arm64_32 | `CGPoint` parameter | Each tuple element has the same type as the underlying scalar of `CGFloat`. |
| A C function pointer or block | `UnsafeRawPointer` or `AnyObject` | Each passes as one pointer. |

For example, requesting `Double` or `String` for `Swift.Int32` throws ``ABIResolutionError/signatureMismatch(_:)``. The error identifies the argument or result. Matching the layout alone doesn't guarantee correct ownership. An ``ABIBridgeValue`` wrapper must also copy and destroy the value as the native type does.

The layout check compares integer and floating-point register components in order, including their offsets. An indirect value needs storage at least as large and as aligned as the declared type. A parameter address, a tuple element's output address, and storage for a direct result too large for registers have distinct roles. If at least two tuple elements pass by address, the compiler puts the oversized direct result's storage first among the outputs.

The check also applies inside tuples, `inout`, and ownership wrappers. Runtime values, closures, and generic or opaque positions use the declaration's convention. A typed error must match the declared type.

The runtime needs a convention for the declared type to compare it with your wrapper. It uses a built-in representation, an ``ABIBridgeSwiftValue`` conformance, a `valueABIs:` entry, or <doc:SwiftFunctionInvocation#Infer-struct-and-enum-conventions>. If lookup reports missing metadata or an undecided convention, supply the declared type's layout with `valueABIs:`.

Some types have no name you can resolve, such as an imported C type without an exported descriptor or a function-local type in an optimized image. In that case, specify the convention on the requested type with `valueABIs:`, ``ABIBridgeValue``, or ``ABIBridgeSwiftValue``. The runtime uses that convention without comparing it with the unavailable type. For example, this getter uses the layout you supply for `UInt32`.

```swift
let uint32 = try runtime.resolveAndWait(.swift(.type("Swift.UInt32")))
let target = try screenType.resolveAndWait(.swift(.getter(
    "target.getter : __C.HIDTarget",
    as: (() -> UInt32).self,
    valueABIs: [uint32: .uint32]
)))
```

## Save a callable request

Use ``NativeRequest`` to save a declaration for later resolution:

```swift
let request = NativeRequest.swift(.function(
    "Example.decorate(_:)",
    as: ((String) -> String).self
))
let decorate = try await runtime.resolve(
    request, in: .framework(named: "Example")
)
let message = try unsafe decorate.unsafeInvoke("Hello")
```

Creating the request performs no lookup. The inner declaration holds the signature, generic arguments, `declaredAs:`, and `valueABIs:`. Supply the scope and loading policy when you resolve it. The defaults are `in: .automatic` and `loading: .ifNeeded`. To select a retained ``NativeImage``, pass `in: .image(image)`.

Requests are reusable values and are `Sendable` when their declaration is `Sendable`; Swift callable declarations are `Sendable`. Equivalent requests reuse completed handles in the same runtime, including the selected declaration and its prepared call. Cache identity includes the signature, generic arguments, ABI options, and acquired images. See <doc:SymbolLookup#Cache-and-loader-lifetime> for invalidation and cache management, and <doc:SwiftAPIMigration> for earlier request spellings.

## Await lookup and preparation

`resolve` can return a cached function without suspending when the runtime can verify it immediately. This applies to automatic lookup and to a retained image with `loading: .loadedOnly`. Image acquisition, search, and call preparation run on a worker. `resolveAndWait` performs that work synchronously and can block the caller, including inside an async function. Both share working symbol indexes while lookups are active.

From `MainActor`, await `resolve` to keep lookup and preparation from blocking the actor:

```swift
@MainActor
func makeMessage() async throws -> String {
    let decorate = try await ABIRuntime.shared.resolve(.swift(.function(
        "Example.decorate(_:)",
        as: ((String) -> String).self
    )))
    return try unsafe decorate.unsafeInvoke("Hello")
}
```

The native signature controls invocation separately. A synchronous signature runs on the caller's executor; an async signature also requires `await` when invoking the handle:

```swift
@MainActor
func loadContents() async throws -> String {
    let load = try await ABIRuntime.shared.resolve(.swift(.function(
        "Example.load(_:)",
        as: (@concurrent (String) async throws -> String).self
    )))
    return try unsafe await load.unsafeInvoke("settings")
}
```

Neither factory invokes the native body or requires earlier preparation. Optional `prepare(_:)` starts work ahead of a later lookup; see <doc:SymbolLookup>.

## Complete callable signatures

Prepared functions, methods, bound methods, and closures use one complete function type as their generic parameter:

```swift
let decorate: NativeSwiftFunction<(String) -> String> = try runtime.resolveAndWait(.swift(.function(
    "Example.decorate(_:)", as: ((String) -> String).self
)))
let load: NativeSwiftFunction<@concurrent (String) async throws -> String> = try runtime.resolveAndWait(.swift(.function(
    "Example.load(_:)", as: (@concurrent (String) async throws -> String).self
)))
```

Invocation can throw bridge errors even when the native signature is nonthrowing. Native failures arrive as ``NativeSwiftError``. Include native errors and async isolation in the function type; see <doc:SwiftErrorABI> and <doc:SwiftAsyncABI>. For changes from earlier handle types, see <doc:SwiftAPIMigration>.

## Supported representations

| Swift representation | Calling behavior |
| --- | --- |
| Bool, signed/unsigned 8–64-bit integers, Int, UInt, Float, Double, CGFloat | Native Swift scalar arguments and results |
| Class references, AnyObject, and their optional forms | Guaranteed arguments and owned results |
| String, Array<Element>, Dictionary<Key, Value>, Set<Element>, and their single-level optional forms | Stable Swift storage with Swift ownership, including element lifetimes |
| `NativeSwiftClosure<Signature>` | Owned callbacks and returned closures; the function signature carries native errors, async effects, and the caller-isolated or concurrent convention |
| Unsafe pointers, OpaquePointer, Selector, and optional pointers | Borrowed pointer values |
| CGPoint, CGSize, CGRect, NSRange | Known fixed value layouts lowered with the Swift ABI |
| Other structs and enums | Conventions inferred from their metadata when binary evidence decides them; see <doc:SwiftFunctionInvocation#Infer-struct-and-enum-conventions> |
| Any, simple and parameterized protocol existentials, and their single-level optional forms | Compiler-managed containers with the native existential calling convention; see <doc:SwiftExistentialValues> |
| ABIBridgeSwiftValue | Actual Swift values with explicit fixed or formally indirect conventions and compiler-owned copying/destruction |
| ABIBridgeValue | Explicit trivial native layouts representable by NativeType's scalar/structure descriptions |
| NativeSwiftValue | Owned runtime values whose native type comes from the declaration or generic binding, including supported opaque results; see <doc:SwiftOpaqueResults> |
| `NativeSwiftValue?` and `NativeSwiftBorrowedValue?` | An Optional of a runtime-only value: nil is the empty case, and a value of the wrapped type is copied into the payload; a result's payload is taken into an owned value. Inout Optionals and Optionals of closures in runtime values are rejected |
| Collections with runtime-only elements, keys, or values | Use the handle representations below when you can't name the native type. |
| Ordinary tuples | Labeled or nested fields with their native Swift layouts, runtime value handles, or closure handles; see <doc:SwiftClosureValues> |
| Ordinary and existential metatypes, including parameterized protocols | Preserve thin values, runtime type metadata, and required witnesses |
| Void | An empty result or explicit empty-tuple argument |
| Optionals that keep their Swift storage, including `UInt32?`, `Double?`, and nested optionals | Use the native enum layout, including its tag. See <doc:ExplicitSwiftValues#Describe-Optionals>. |
| `NativeSwiftClosure<Signature>?` | A null function pointer represents `nil`. Nested optional closures are unsupported. |

The call interface uses Swift register and stack conventions, including direct and indirect results. There is no fixed argument-count limit.

Use ``ABIBridgeSwiftValue`` for an imported struct or enum with an established fixed or formally indirect ABI; see <doc:ExplicitSwiftValues>. Its layout must match the declaration's field offsets, padding, and passing convention. A C-compatible storage description cannot describe every Swift value.

Signatures outside these representations require a compiled adapter. <doc:ManagedSwiftValues> shows a C-compatible storage bridge for managed structs and imported resilient values. Closure, existential, and generic support has its own boundaries in the linked guides.

### Collections with runtime-only types

Use the declared collection type when you can name all of its types. For example, a native `Set<Int64>` takes a `Set<Int64>`. An `inout [String]` parameter uses `NativeSwiftInout<[String]>`.

When an element, key, or value is only available at runtime, use `NativeSwiftValue` in that position, or `NativeSwiftValue?` for an optional. The following conversions require at least one such handle.

| Native type | Requested type when `Record` is unavailable |
| --- | --- |
| `[Record]` or `Set<Record>` | `[NativeSwiftValue]` |
| `[Record?]` | `[NativeSwiftValue?]` |
| `[String: Record]` | `[String: NativeSwiftValue]` or `[(key: String, value: NativeSwiftValue)]` |
| `[Record: Int64]` | `[(key: NativeSwiftValue, value: Int64)]` |

Use an array of labeled pairs when the key is a handle. A dictionary with a native key can use either form. The bridge checks element types and copies elements in both directions.

Sets and dictionaries return elements in iteration order. On input, a set keeps the first of any equal members. A dictionary keeps the first key and the last value for each group of equal keys. Collections containing handles can't be passed as `inout` or nested more deeply, as in `[NativeSwiftValue]?` or `[[NativeSwiftValue]]`.

### Optional representations

Swift splits an optional's payload and tag into pointer-sized integer components. On arm64 and arm64e, `UInt32?` takes one integer register and `Double?` takes two. On arm64_32 they take two and three registers, respectively. A payload with an unused representation, such as `Bool`, can use it for `nil`. The bridge rejects nonpointer `ABIBridgeValue?` and optionals of thin metatypes.

An optional closure that depends on generic parameters uses the declaration's abstraction, like a nonoptional closure. A `NativeSwiftValue` containing an optional closure uses Swift's storage for that type. An explicit ABI must describe the same convention.

## Infer struct and enum conventions

When a struct or enum has no built-in representation, ``ABIBridgeSwiftValue`` conformance, or `valueABIs:` entry, the runtime tries to infer how to pass it. This applies to arguments, results, `self`, and values inside optionals, tuples, and closure signatures. It also applies when you pass a ``NativeSwiftValue``.

Inference requires the declaration's own type. A wrapper with a different name needs an explicit ABI. Inside an optional, the wrapper needs an ``ABIBridgeSwiftValue`` conformance because its optional layout can differ from the native one.

A *loadable* value can pass in registers. It passes indirectly if it needs more than four registers. An *address-only* value always passes by address. A type is address-only if it is resilient to clients or contains an address-only field, such as a resilient value, a `weak` or non-native `unowned` reference, an opaque existential, or a stored `some P` property without a class constraint.

### When to supply a layout

If lookup throws ``ABIResolutionError/metadataUnavailable(_:)``, check the type and module in the error. The message identifies the missing information and the ABI to supply. Missing symbols alone can't establish a calling convention.

For example, stripping local accessors can hide the declared type of a stored property. A generic instance such as `Range<Int>` can also lack enough information about library evolution. If the compiler's layout is known, use `valueABIs:` for a single request or adopt ``ABIBridgeSwiftValue`` for repeated use.

### How the runtime decides

Swift metadata doesn't record `@frozen`. The runtime reads reflection records at the offsets in the type metadata and checks that the fields reproduce the value's size and alignment. Two kinds of compiler records can establish that a value is loadable.

1. **Static value witnesses.** For a nongeneric value, a clear addressable-for-dependencies bit can rule out resilient storage and non-class-bound opaque fields. The runtime uses this fact only if another type in the same module sets the bit and the fields explain the witnesses' plain-old-data (POD) classification. Swift 6.1 and earlier never set this bit. This rule also covers the value's fields, including generic instances.
2. **Field layouts.** For a generic instance, or a nongeneric value whose fields explain its POD classification, lookup can check each field separately. The type must be nonresilient, have no opaque stored properties, and contain only loadable fields.

A trivial property descriptor for a stored `var` on a struct or class indicates that its module was built without library evolution. A nested type declared in an extension belongs to the extension's module. Alternatively, a different module may have laid out a value containing this type. That requires static metadata for the containing value and every intermediate value. The runtime lays out generic instances itself, so they can't establish this fact.

Reflection can show an opaque property's underlying type instead of its declared type. Lookup needs a symbol naming the declared type of each stored property, including properties in nested structs. Enum payloads can't be opaque. Public properties have descriptors. Internal and private properties can have exported variable initializers or local accessors. Stripping removes the local accessors.

For a generic declaration, the symbols name its type parameters. The runtime combines the field records with the instance's arguments.

A generic instance's value witnesses can come from its field layouts or the unsubstituted pattern. Lookup ignores those witnesses. An `unowned` field is loadable for a native reference-counted Swift class and address-only for another class or a class-bound existential without a superclass. A different referent, such as an existential with a superclass, can leave the convention undecided.

### When a value must pass by address

- A nongeneric value has runtime-initialized metadata or static value witnesses that don't support a bitwise take. For example, a nongeneric type that stores a resilient value from another module needs runtime initialization.
- The image exports the enum's case symbols, which identify a resilient enum.
- No field accounts for the addressable-for-dependencies bit, and the module exports symbols specific to library evolution. Examples include enum case symbols, dispatch thunks, method lookup functions, and descriptors of stored properties.

### When records are inconclusive

A field such as `String` can explain why a value sets the addressable-for-dependencies bit. In a module built with library evolution, even a frozen type can then be inconclusive unless another module laid it out. A stored property of opaque type, including a class-bound one, can also prevent inference.

Older binaries can lack the necessary records. Swift 6.1 and earlier left the bit clear even for values containing a `String`, as a `@sensitive` struct also does. Swift 5 compilers could emit nontrivial descriptors for public stored properties of nonfrozen types even without library evolution.

The field-layout check assumes that a module name identifies one module per image. For Swift 5.1 through 5.4 it also assumes that enabling library evolution gave each stored `var` a nontrivial descriptor.

If the result can be nonescapable, include lifetime dependencies in `declaredAs:`. Without them, a directly passed borrowed parameter or `self` can remain undecided when the bit is set, even for a loadable value containing a `String`. A generic instance also remains undecided unless it already passes by address. A tuple parameter containing either kind remains undecided regardless of size. The static-witness rule above establishes a clear bit and keeps its convention. See <doc:SwiftOpaqueResults#Inputs-that-the-result-can-borrow-from>.

When the evidence leaves the question open, a parameter, a result, a typed error, or `self` still passes by address if the value's frozen lowering already exceeds four registers, because both conventions then agree. An element of a tuple parameter counts as a parameter; an element of a tuple result does not. Otherwise preparation throws ``ABIResolutionError/metadataUnavailable(_:)``, naming the type, its module, the missing evidence, and the explicit ABI to supply.

### Experimental compiler features

For the following types, specify the ABI explicitly. Inference can choose the wrong convention.

- A `@frozen @_addressableForDependencies` type outside the SDK, which the `AddressableTypes` feature allows, sets the addressable-for-dependencies bit itself. In a library-evolution module, ABIBridge reads it as resilient and passes it by address, while the compiler passes it directly.
- A `@sensitive` struct is address-only, but metadata omits the attribute. Lookup can detect the mismatch if all fields are trivial to copy or a field such as `String` sets the bit while the struct leaves it clear. A containing value can also remain undecided. If a field needs a nontrivial copy without setting the bit, as in a struct containing only class references and integers, lookup can pass the struct directly by mistake. Generic `@sensitive` structs have the same risk.

### Closure signatures on arm64e

The discriminator for a closure pointer depends on the declaration of each struct and enum in its signature. For a type declared in an extension of a generic type, the runtime name can omit the extension's generic signature. Context descriptors can omit marker protocols such as `Sendable`.

In this case, lookup needs the nominal type descriptor symbol. It can use an exported symbol or a local symbol in an unstripped image. For a nongeneric extension, or an unconstrained extension in the extended type's own module, lookup can use the runtime name.

Private, file-private, and function-local types, including types nested inside them, use a discriminator in the declaration and an anonymous context address in the runtime name. Lookup needs the local descriptor symbol or, for a directly enclosing anonymous context, the name recorded by a `-g -Onone` build.

If those names are missing, preparation throws ``ABIResolutionError/metadataUnavailable(_:)``. Use a compiled adapter. Architectures that don't compute these discriminators don't need those names for closure authentication.

### Types that need an explicit ABI

Inference rejects imported C structs and unions, tuple fields containing metatypes, SIMD vectors, `Float16`, `Int128`, and noncopyable values with ``ABIResolutionError/unsupportedDeclaration(_:)``.

A `valueABIs:` entry applies to types named in the signature, including optional payloads and tuple elements. Inside an optional, use the declared type, not an adapter's host type. If inference fails on a field or enum payload, describe the containing type. An ``ABIBridgeSwiftValue`` conformance applies wherever the type occurs, including fields.

## Ownership and isolation

Object, String, and collection arguments stay alive through the call, including supported optional forms. Results transfer Swift ownership to the caller; pointer results remain borrowed. Collection keys, values, and elements use compiler-owned copying and destruction, so they need no standalone direct-call representation. Collections keep their copy-on-write behavior, and an optional collection distinguishes nil from an empty one.

Custom wrappers establish their own native value contract. Their returned ``NativeValue`` retains the resolved symbol.

The function retains its implementation image. Keep an image owner alive while a foreign value can execute code from that image, including destruction. A loaded Swift image can also be retained by the Swift runtime independently of explicit loader references.

The prepared handle is Sendable and can be reused concurrently with separate storage for each call. Synchronous invocation runs on the caller's executor; the caller must satisfy the declaration's actor and thread requirements. Async invocation preserves the caller's task and resumes on its executor.

## Declaration conventions

Use ``NativeSwiftInout``, ``NativeSwiftBorrowing``, and ``NativeSwiftConsuming`` for explicit parameter conventions; see <doc:SwiftArgumentConventions>. Bind generic parameters and packs with `genericArguments:` as described in <doc:GenericSwiftValues>. The caller establishes the native signature and ownership; a source name or storage size alone does not prove ABI compatibility.

Incorrect signatures, invalid pointers, and violated ownership or isolation contracts can corrupt memory. The unsafe invocation boundary exposes that responsibility; conversion and resolution failures use Swift errors.

## Pass variadic arguments

A native `T...` parameter takes one `Array<T>` argument in the call signature. For `func collect(_ values: String...) -> [String]`, use the complete declaration to select the variadic overload:

```swift
let collect = try runtime.resolveAndWait(.swift(.function(
    "Example.collect(Swift.String...) -> [Swift.String]",
    as: (([String]) -> [String]).self
)))
let values = try unsafe collect.unsafeInvoke(["first", "second"])
```

An empty array supplies zero variadic elements. A label-only name cannot tell a variadic parameter from an array parameter, so keep `...` in the complete declaration when selecting a variadic overload.

The same array representation applies to generic functions and initializers. A ``NativeSwiftValue`` argument must contain the native `Array<T>` value. Ordinary functions borrow it, while allocating initializers consume it under the ownership rules in <doc:SwiftArgumentConventions>. When supplying `declaredAs:`, retain `T...` in the source signature and use `Array<T>` in the callable signature.

## Architecture support

The backend provides Swift register/stack call stubs for arm64, arm64e, and arm64_32 (see <doc:Architectures>). Arm64e builds authenticate the target using the function-pointer schema supplied by the native backend.

The register assignments follow the [Swift calling convention summary](https://github.com/swiftlang/swift/blob/main/docs/ABI/CallingConventionSummary.rst); integer-field coalescing follows [Clang's Swift ABI implementation](https://github.com/llvm/llvm-project/blob/main/clang/lib/CodeGen/SwiftCallingConv.cpp).
