import ABIBridge
import SwiftUI

/// A SwiftUI wrapper for a native view whose concrete type can remain private.
///
/// Resolve a factory returning `some View` with `NativeSwiftValue` as the result type. Pass the result to ``init(_:)`` on `MainActor`. See <doc:DisplayingNativeViews> for an example.
///
/// The view's body runs on `MainActor`. The view isn't `Sendable` because its hidden state may belong to a specific thread or actor.
///
/// Copies share the native value and keep its implementation images loaded. Keep the view or its host alive while the view is in use.
public nonisolated struct NativeSwiftView: View {
    private let storage: Storage

    /// Creates an owned, type-erased view from an opaque native result.
    ///
    /// - Parameter value: A live, copyable result whose concrete type conforms to `View`.
    /// - Throws: `ABIInvocationError.incompatibleValue` if the result doesn't conform to `View`,
    ///   or `NativeSwiftValueError` if the value cannot be copied or accessed.
    @MainActor public init(_ value: NativeSwiftValue) throws {
        let content = try value.withCopy { payload in
            guard let view = payload as? any View else {
                throw ABIInvocationError.incompatibleValue(
                    expected: "any SwiftUI.View", actual: String(reflecting: Swift.type(of: payload)))
            }
            return AnyView(view)
        }
        storage = Storage(owner: value, content: content)
    }

    /// The type-erased content of the native view.
    @MainActor public var body: some View { storage.content! }

    private final class Storage {
        let owner: NativeSwiftValue
        var content: AnyView?
        init(owner: NativeSwiftValue, content: AnyView) {
            self.owner = owner
            self.content = content
        }
        deinit {
            // The erased value can execute native destruction code. Explicitly
            // release it before the last implementation-image owner.
            withExtendedLifetime(owner) { content = nil }
        }
    }
}
