import ABIBridgeCore
import Foundation

/// The incoming subobject and a callback-scoped continuation. The receiver and other pointers remain borrowed; this value does not extend the native call.
public struct NativeVirtualInvocation<Result, each Argument>: CustomStringConvertible {
    /// The requested method declaration, or `nil` for a slot selected by an adapter.
    ///
    /// The declaration remains available after the callback returns. A previous replacement may have changed the implementation.
    public let declaration: NativeDeclaration?

    /// The function type supplied at registration, excluding any hidden arguments.
    public var signature: ((repeat each Argument) -> Result).Type {
        ((repeat each Argument) -> Result).self
    }

    /// The registered declaration and signature, available even after the callback returns.
    public let description: String

    /// The exact incoming base-subobject pointer, without a complete-object cast.
    public let receiver: UnsafeMutableRawPointer
    fileprivate let frame: FunctionCallbackFrame
    fileprivate let callSignature: FunctionCallbackSignature<Result, repeat each Argument>

    /// Calls the next callback or captured adjustment thunk with the same receiver. May run only on the incoming thread before this callback returns.
    public func proceed(_ values: repeat each Argument) throws -> Result {
        do {
            return try frame.use { pointer in
                let storage = NativeValueStorage(
                    size: MemoryLayout<UnsafeMutableRawPointer>.size,
                    alignment: MemoryLayout<UnsafeMutableRawPointer>.alignment
                )
                storage.store(receiver)
                return try callSignature.proceed(pointer, prefix: [storage], repeat each values)
            }
        } catch FunctionCallbackFrameError.expiredInvocation {
            throw NativeHookInvocationError.expiredInvocation
        } catch FunctionCallbackFrameError.wrongThread {
            throw NativeHookInvocationError.wrongThread
        }
    }
}

/// A callback registration for a shared virtual table entry.
///
/// Later callbacks wrap earlier ones. Invalidation releases captured values after the last active call finishes. The published entry point retains its code, images, and table owners for the life of the process.
public final class NativeVirtualHook: @unchecked Sendable {
    /// The selected slot's state and immutable installation/rollback effects.
    public struct Slot: Sendable {
        /// The address of the virtual table slot.
        public let address: UInt
        /// The registration state and pointer ownership at the time of inspection.
        public let status: NativeHookSlotStatus
        /// The result of installing the dispatcher in this slot.
        public let mutation: NativePointerSlotMutation
        /// The result of rolling back this slot after an installation failure.
        public let rollback: NativePointerSlotMutation
    }
    let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle = handle }
    /// The slot's state when inspected, or `nil` if preparation failed before selecting a slot.
    ///
    /// You can still inspect the slot after invalidation or replacement by another writer.
    public var slot: Slot? {
        guard ABIVirtualHookHasEntry(handle) else { return nil }
        let status: NativeHookSlotStatus
        switch ABIVirtualHookGetStatus(handle) {
        case 0: status = .invalidated
        case 1: status = .active
        case 2: status = .displaced
        default: status = .unreadable
        }
        return Slot(
            address: ABIVirtualHookGetSlot(handle),
            status: status,
            mutation: NativePointerSlotMutation(ABIVirtualHookGetMutation(handle)),
            rollback: NativePointerSlotMutation(ABIVirtualHookGetRollback(handle))
        )
    }
    /// Removes this callback from future snapshots without waiting or restoring the slot. A pointer copied after publication stays callable as pass-through.
    public func invalidate() { ABIInvalidateVirtualHook(handle) }
    deinit { ABIReleaseVirtualHook(handle) }
}

/// An install failure retaining any partial effects and rollback results.
public struct NativeVirtualHookInstallationError: Error {
    /// The error that interrupted installation, before any rollback attempt.
    public let underlyingError: any Error
    /// Invalidated registration; inspect its slot for partial publication/cleanup.
    public let registration: NativeVirtualHook
}

extension NativeVTable.Entry {
    /// Intercepts calls through this entry for every object using the shared table.
    ///
    /// The signature describes explicit C-compatible arguments, excluding this. The callback runs synchronously on the incoming thread; its continuation preserves the incoming subobject and any adjustment/covariant-return thunk. If it throws before proceeding, the original arguments pass through; otherwise the last completed result is preserved and onFailure is notified.
    ///
    /// Direct/devirtualized calls bypass the entry. Construction/destruction, native exception unwinding and nontrivial C++ ownership need native adapters. Table layout, actual signature, thread requirements and synchronization with external writers remain caller responsibilities. Protected tables can refuse installation. Published entries retain table owners for process lifetime; use callback captures for resources that should release on invalidation.
    /// - Throws: Signature/conversion errors or `NativeVirtualHookInstallationError`
    ///   preserving partial publication and failed cleanup.
    @unsafe public func hookSharedCalls<Result, each Argument>(
        as signature: ((repeat each Argument) -> Result).Type,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (
                NativeVirtualInvocation<Result, repeat each Argument>, repeat each Argument
            ) throws -> Result
    ) throws -> NativeVirtualHook {
        try unsafe install(
            on: nil,
            as: signature,
            onFailure: onFailure,
            body: body
        )
    }

    /// Intercepts calls through this shared slot only for the supplied C++ subobject.
    ///
    /// Pass the exact base subobject used as the incoming receiver. Other receivers
    /// continue through the chain with their original arguments. The callback retains
    /// the receiver storage through its last in-flight call. Keep borrowed objects alive
    /// for that interval and allow final release on the thread retiring the callback.
    /// Table storage and code owners still have the shared hook's process lifetime.
    ///
    /// The signature excludes the receiver. The caller establishes the native layout,
    /// ABI, thread requirements and synchronization with external writers as for
    /// `hookSharedCalls`. Direct and devirtualized calls bypass the table.
    /// - Throws: Signature errors or a hook installation error preserving partial effects.
    @unsafe public func hookCalls<Result, each Argument>(
        on object: NativeCXXObject,
        as signature: ((repeat each Argument) -> Result).Type,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (
                NativeVirtualInvocation<Result, repeat each Argument>, repeat each Argument
            ) throws -> Result
    ) throws -> NativeVirtualHook {
        try unsafe install(
            on: object.storage,
            as: signature,
            onFailure: onFailure,
            body: body
        )
    }

    @unsafe private func install<Result, each Argument>(
        on receiverStorage: NativeValue?,
        as signature: ((repeat each Argument) -> Result).Type,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (
                NativeVirtualInvocation<Result, repeat each Argument>, repeat each Argument
            ) throws -> Result
    ) throws -> NativeVirtualHook {
        let prepared = try FunctionCallbackSignature<Result, repeat each Argument>()
        let declaration = self.declaration
        let description = hookDescription(
            declaration: declaration,
            signature: signature,
            unnamed: "<virtual entry \(index)>"
        )
        var types: [RuntimeValueType] = []
        for codec in repeat each prepared.arguments { types.append(codec.type) }
        let box = FunctionCallbackBox(
            result: prepared.result.type,
            parameters: types,
            retaining: receiverStorage,
            invoke: { pointer in
                let frame = FunctionCallbackFrame(pointer); defer { frame.expire() }
                var error: OpaquePointer?
                guard let receiver = ABIVirtualInvocationGetReceiver(pointer, &error) else {
                    if let error { throw consumeRuntimeCallFailure(error) }
                    throw ABIResolutionError.invalidAddress
                }
                let values = try prepared.decodeArguments(pointer, startingAt: 1)
                let output = try body(
                    .init(
                        declaration: declaration,
                        description: description,
                        receiver: receiver,
                        frame: frame,
                        callSignature: prepared
                    ),
                    repeat each values
                )
                if Result.self == Void.self {
                    guard ABIVirtualInvocationSetResult(pointer, nil, 0, &error) else {
                        throw consumeRuntimeCallFailure(error)
                    }
                } else {
                    let result = try prepared.result.encode(output)
                    guard
                        ABIVirtualInvocationSetResult(
                            pointer,
                            result.address,
                            prepared.result.type.size,
                            &error
                        )
                    else { throw consumeRuntimeCallFailure(error) }
                }
            },
            failure: onFailure
        )
        let parameters: [OpaquePointer?] = types.map(\.handle)
        let context = Unmanaged.passRetained(box).toOpaque()
        let owner = Unmanaged.passRetained(table).toOpaque()
        let hook = withExtendedLifetime(image) {
            unsafe table.storage.withUnsafeBytes { bytes in
                let info = ABIVirtualEntryInfo(
                    addressPoint: bytes.baseAddress,
                    entryCount: table.entryCount,
                    index: index,
                    key: authentication.keyCode,
                    discriminator: authentication.discriminator,
                    addressDiversity: authentication.addressDiversity
                )
                func register(_ receiver: UnsafeRawPointer?) -> OpaquePointer {
                    parameters.withUnsafeBufferPointer { parameters in
                        ABIInstallVirtualHook(
                            info,
                            receiver,
                            owner,
                            { Unmanaged<NativeVTable>.fromOpaque($0!).release() },
                            box.result.handle,
                            parameters.baseAddress,
                            parameters.count,
                            context,
                            { context, call, _ in
                                invokeFunctionCallback(
                                    Unmanaged<FunctionCallbackBox>.fromOpaque(context!)
                                        .takeUnretainedValue(),
                                    call!
                                )
                            },
                            { context, error in
                                Unmanaged<FunctionCallbackBox>.fromOpaque(context!)
                                    .takeUnretainedValue().failure(virtualHookFailure(error!))
                            },
                            { Unmanaged<FunctionCallbackBox>.fromOpaque($0!).release() }
                        )!
                    }
                }
                if let receiverStorage {
                    return unsafe receiverStorage.withUnsafeBytes { register($0.baseAddress) }
                }
                return register(nil)
            }
        }
        let registration = NativeVirtualHook(hook)
        if let error = ABIVirtualHookGetFailure(hook) {
            throw NativeVirtualHookInstallationError(
                underlyingError: virtualHookFailure(error),
                registration: registration
            )
        }
        return registration
    }
}

private func virtualHookFailure(_ error: OpaquePointer) -> NSError {
    NSError(
        domain: "ABIBridge.VirtualHook",
        code: Int(ABIResolutionFailureGetCode(error)),
        userInfo: [
            NSLocalizedDescriptionKey: String(cString: ABIResolutionFailureGetMessage(error))
        ]
    )
}
