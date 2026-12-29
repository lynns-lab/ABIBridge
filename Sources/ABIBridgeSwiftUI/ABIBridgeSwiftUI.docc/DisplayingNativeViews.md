# Displaying native SwiftUI views

Wrap the result of a native `some View` factory in ``NativeSwiftView``.

## Add the product

Add the ABIBridgeSwiftUI product to your SwiftUI consumer:

```swift
.product(name: "ABIBridgeSwiftUI", package: "ABIBridge")
```

## Load and display a view

Suppose a loaded module defines `func makePanel(_ title: String) -> some View`. Resolve it with `NativeSwiftValue` as its result type, then create the view on `MainActor`.

```swift
import ABIBridge
import ABIBridgeSwiftUI
import SwiftUI

@MainActor
func loadPanel(title: String) throws -> NativeSwiftView {
    let make = try ABIRuntime.shared.resolveAndWait(.swift(.function(
        "Example.makePanel(_:)",
        as: ((String) -> NativeSwiftValue).self
    )))
    return try NativeSwiftView(unsafe make.unsafeInvoke(title))
}
```

Place the result in your hierarchy, apply modifiers, or pass it to `UIHostingController` or `NSHostingView`. You don't need to import the provider's module. The arguments, return convention, and isolation must match the factory's declaration.

## Preserve ownership and isolation

Copies of ``NativeSwiftView`` share the native result and keep its implementation images loaded. You can release the original result and call handle after construction. The view releases its content before releasing those images.

Create and display the view on `MainActor`. Keep the view or its host alive while the UI is visible. If you extract another value from the opaque result, retain any code it needs separately.

If the result doesn't conform to `View`, the initializer throws `ABIInvocationError.incompatibleValue` with the actual runtime type. If it can't access or copy the result, it throws `NativeSwiftValueError`. Both failures leave the original result unchanged.

## Supported integration paths

NativeSwiftView wraps owned opaque results using the provider's View conformance. It does not supply SwiftUI value layouts, synthesize generic arguments, or call undocumented SwiftUI APIs. For compiled hosts, explicit Text/Image/Color/AnyView layouts, and compiled generic specializations, see [SwiftUI interoperability](https://lynns-lab.github.io/ABIBridge/documentation/abibridge/swiftuiinteroperability).

State and view identity follow normal SwiftUI behavior. An Observable model captured by the native view continues to drive updates, and native callbacks can be retained by the view. Replacing the erased underlying type follows AnyView's standard hierarchy replacement semantics.
