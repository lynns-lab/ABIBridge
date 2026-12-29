import ABIBridgeCore
import ABIBridgeCore.Backend
import Foundation
import Darwin

/// The next step in an imported function call, valid on the calling thread until the callback returns.
///
/// `proceed` calls the next callback or the captured implementation. Saving the continuation doesn't extend the call or the lifetime of borrowed arguments and pointer results.
public struct NativeImportedFunctionInvocation<Result, each Argument>: CustomStringConvertible {
    fileprivate let frame: FunctionCallbackFrame
    fileprivate let callSignature: FunctionCallbackSignature<Result, repeat each Argument>

    /// The declaration requested at registration, which remains available after the callback returns.
    ///
    /// A previous replacement may have changed the implementation at that address.
    public let declaration: NativeDeclaration

    /// The function type supplied at registration, excluding any hidden arguments.
    public var signature: ((repeat each Argument) -> Result).Type {
        ((repeat each Argument) -> Result).self
    }

    /// The registered declaration and signature, available even after the callback returns.
    public let description: String

    /// Calls the next implementation with the supplied arguments. A later callback error preserves the most recently completed continuation result.
    public func proceed(_ values: repeat each Argument) throws -> Result {
        do { return try frame.use { try callSignature.proceed($0,repeat each values) } }
        catch FunctionCallbackFrameError.expiredInvocation { throw NativeHookInvocationError.expiredInvocation }
        catch FunctionCallbackFrameError.wrongThread { throw NativeHookInvocationError.wrongThread }
    }
}

/// A callback registration for an imported function in one or more loaded images.
///
/// Later registrations wrap earlier ones. Invalidation affects future calls and leaves other writers' changes intact. Active calls keep their callbacks until they return.
///
/// Published entry points keep their code and images loaded for the life of the process, even when they pass calls straight through. Callback captures can be released independently.
public final class NativeImportedFunctionHook: @unchecked Sendable {
    /// A slot's copied state and installation/rollback outcomes.
    public struct Slot: Sendable {
        /// The address of the import pointer.
        public let address: UInt
        /// The registration state and pointer ownership at the time of inspection.
        public let status: NativeHookSlotStatus
        /// The result of installing the dispatcher in this slot.
        public let mutation: NativePointerSlotMutation
        /// The result of rolling back this slot after an installation failure.
        public let rollback: NativePointerSlotMutation
    }
    let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle=handle }
    /// Snapshots remain available after invalidation or external displacement.
    public var slots: [Slot] {
        (0..<ABIImportedHookGetSlotCount(handle)).map { index in
            let status: NativeHookSlotStatus
            switch ABIImportedHookGetSlotStatus(handle, index) {
            case 0: status = .invalidated;
            case 1: status = .active;
            case 2: status = .displaced;
            default: status = .unreadable
            }
            return Slot(
                address: ABIImportedHookGetSlot(handle, index),
                status: status,
                mutation: NativePointerSlotMutation(ABIImportedHookGetMutation(handle, index)),
                rollback: NativePointerSlotMutation(ABIImportedHookGetRollback(handle, index))
            )
        }
    }
    /// Removes the callback from future calls without waiting for active calls.
    ///
    /// Repeated calls have no effect. The import pointers and published entry points stay in place.
    public func invalidate() { ABIInvalidateImportedHook(handle) }
    deinit { ABIReleaseImportedHook(handle) }
}

/// Preserves the original install failure, failed slot and any partial effects.
public struct NativeImportedHookInstallationError: Error {
    /// The error that interrupted installation, before any rollback attempt.
    public let underlyingError: any Error
    /// Nil for declaration/signature preparation failure before a slot is selected.
    public let failedIndex: Int?
    /// Invalidated registration; inspect its slots for publication/rollback results.
    public let registration: NativeImportedFunctionHook
}

func prepareImportedCallback<Result, each Argument>(
    declaration: NativeDeclaration, as signature: ((repeat each Argument) -> Result).Type,
    onFailure: @escaping @Sendable (any Error) -> Void,
    body:
        @escaping @Sendable (
            NativeImportedFunctionInvocation<Result, repeat each Argument>, repeat each Argument
        ) throws -> Result
) throws -> FunctionCallbackBox {
    let prepared = try FunctionCallbackSignature<Result, repeat each Argument>(
        declaration: declaration
    )
    let description = hookDescription(
        declaration: declaration,
        signature: signature,
        unnamed: "<imported function>"
    )
    var types: [RuntimeValueType] = []
    for codec in repeat each prepared.arguments { types.append(codec.type) }
    return FunctionCallbackBox(
        result: prepared.result.type,
        parameters: types,
        declaration: declaration,
        invoke: { pointer in
            let frame = FunctionCallbackFrame(pointer); defer { frame.expire() }
            let values = try prepared.decodeArguments(pointer)
            let output = try body(
                .init(
                    frame: frame,
                    callSignature: prepared,
                    declaration: declaration,
                    description: description
                ),
                repeat each values
            )
            var error: OpaquePointer?
            if Result.self == Void.self {
                guard ABIImportedInvocationSetResult(pointer, nil, 0, &error) else {
                    throw consumeImportedHookFailure(error, declaration: declaration)
                }
            } else {
                let storage = try prepared.result.encode(output)
                guard
                    ABIImportedInvocationSetResult(
                        pointer,
                        storage.address,
                        prepared.result.type.size,
                        &error
                    )
                else { throw consumeImportedHookFailure(error, declaration: declaration) }
            }
        },
        failure: onFailure
    )
}

func importedHookFailure(_ failure: OpaquePointer, declaration: NativeDeclaration) -> any Error {
    let code = Int(ABIResolutionFailureGetCode(failure))
    let message = String(cString: ABIResolutionFailureGetMessage(failure))
    switch code {
    case Int(ABIFailureImageUnavailable): return ABIResolutionError.imageUnavailable
    case Int(ABIFailureImageNotLoaded): return ABIResolutionError.imageNotLoaded
    case Int(ABIFailureDeclarationNotFound):
        return ABIResolutionError.declarationNotFound(declaration)
    case Int(ABIFailureSignatureMismatch):
        return ABIResolutionError.signatureMismatch(
            .init(
                declaration: declaration,
                expected: "A compatible fixed C ABI signature",
                found: [message]
            )
        )
    case Int(ABIFailureUnsupportedDeclaration), Int(ABIFailureInvalidRequest):
        return ABIResolutionError.unsupportedDeclaration(message)
    case Int(ABIFailureMetadataUnavailable): return ABIResolutionError.metadataUnavailable(message)
    case Int(ABIFailureImageChanged): return ABIResolutionError.imageChanged
    case Int(ABIFailureInvalidAddress): return ABIResolutionError.invalidAddress
    default:
        return NSError(
            domain: "ABIBridge.ImportedHook",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

func consumeImportedHookFailure(
    _ failure: OpaquePointer?,
    declaration: NativeDeclaration?
) -> any Error {
    guard let failure, let declaration else { return consumeRuntimeCallFailure(failure) }
    defer { ABIReleaseResolutionFailure(failure) }
    return importedHookFailure(failure, declaration: declaration)
}

extension ABIRuntime {
    /// Hooks supported C ABI calls through references in the selected loaded images.
    ///
    /// `importer` identifies callers, while `provider` optionally filters the recorded dependency name (including a reexport facade). Neither loads images. Source names are resolved automatically; no mangled string is required. Callbacks run synchronously on the incoming thread, without an actor hop. If a callback throws before proceeding, its original arguments pass through; otherwise its latest completed result is preserved and the error is reported.
    ///
    /// Signature, pointee/code lifetime and external-writer synchronization are caller requirements. Unresolved lazy imports must first be called normally. Supported ARM64 TPRO storage uses a thread-scoped write; unavailable protection mechanisms can reject installation. Direct/inlined calls and previously copied function pointers that bypass these slots are not intercepted.
    /// - Returns: An owner for this callback across the matched import slots.
    /// - Throws: Resolution/signature errors or `NativeImportedHookInstallationError`
    ///   preserving partial publication and rollback failures.
    ///
    /// Registration preparation runs on a worker without blocking the caller's executor. The request must describe a fixed signature.
    @unsafe public func hookImportedCalls<Result, each Argument>(
        _ request: NativeRequest<NativeFunctionRequest<Result, repeat each Argument>>,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (
                NativeImportedFunctionInvocation<Result, repeat each Argument>, repeat each Argument
            ) throws -> Result
    ) async throws -> NativeImportedFunctionHook {
        try await NativePreparation.run {
            try unsafe self.hookImportedCallsAndWait(
                request,
                in: importer,
                from: provider,
                onFailure: onFailure,
                body: body
            )
        }
    }

    /// Prepares an imported-call registration synchronously on the caller's thread.
    ///
    /// Image selection, incoming-thread callbacks, lifetime, and failures follow
    /// `hookImportedCalls`. The provider filters import records without being loaded or resolved.
    @unsafe public func hookImportedCallsAndWait<Result, each Argument>(
        _ request: NativeRequest<NativeFunctionRequest<Result, repeat each Argument>>,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (
                NativeImportedFunctionInvocation<Result, repeat each Argument>, repeat each Argument
            ) throws -> Result
    ) throws -> NativeImportedFunctionHook {
        let declaration = request.declaration.nativeDeclaration
        let signature = ((repeat each Argument) -> Result).self
        guard request.declaration.variadicFrom == nil else {
            throw ABIResolutionError.unsupportedDeclaration(
                "Imported-call hooks require a fixed C ABI signature."
            )
        }
        let selection = try RuntimeImportedFunctionSelection(
            resolver: resolver.runtime,
            declaration: declaration,
            importer: importer,
            provider: provider
        )
        let box = try prepareImportedCallback(
            declaration: declaration,
            as: signature,
            onFailure: onFailure,
            body: body
        )
        let types = box.parameters
        let context = Unmanaged.passRetained(box).toOpaque()
        let selected = selection.retainedHandle(); defer { ABIReleaseImportSelection(selected) }
        let handles: [OpaquePointer?] = types.map(\.handle)
        let handle = withExtendedLifetime(box) {
            handles.withUnsafeBufferPointer { parameters in
                ABICreateImportedHook(
                    selected,
                    box.result.handle,
                    parameters.baseAddress,
                    parameters.count,
                    context,
                    { context, call, error in
                        invokeFunctionCallback(
                            Unmanaged<FunctionCallbackBox>.fromOpaque(context!)
                                .takeUnretainedValue(),
                            call!
                        )
                    },
                    { context, error in
                        Unmanaged<FunctionCallbackBox>.fromOpaque(context!).takeUnretainedValue()
                            .reportNativeFailure(error!)
                    },
                    { context in Unmanaged<FunctionCallbackBox>.fromOpaque(context!).release() }
                )!
            }
        }
        let hook = NativeImportedFunctionHook(handle)
        if let error = ABIImportedHookGetFailure(handle) {
            let index = ABIImportedHookGetFailedIndex(handle)
            throw NativeImportedHookInstallationError(
                underlyingError: importedHookFailure(error, declaration: declaration),
                failedIndex: index < 0 ? nil : index,
                registration: hook
            )
        }
        return hook
    }
}
