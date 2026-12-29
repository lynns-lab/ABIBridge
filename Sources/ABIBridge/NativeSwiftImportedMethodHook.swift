import ABIBridgeRuntime

extension NativeSwiftMethod {
    // Swift 6.4.4 mismanages async task allocations when a same-type requirement
    // decomposes Signature into a parameter pack. Transparent entry thunks keep
    // that requirement out of the implementation frame, including in Debug builds.

    /// Intercepts importing references to this concrete Swift instance member.
    ///
    /// The callback receives scoped access to the incoming receiver. Import selection, chaining, failure recovery, and process-lived code follow <doc:SwiftFunctionHooks>. Import hooks act independently of metadata dispatch unless both select the same pointer slot.
    ///
    /// Value receivers use the representation selected at lookup. Mutating methods keep the caller's receiver address; consuming methods receive independent owned storage for each continuation. Lifecycle entries, coroutines, and unestablished layouts need separate support. See <doc:SwiftMethodHooks> for receiver access.
    ///
    /// - Parameters:
    ///   - importer: Loaded images containing references to the implementation.
    ///   - provider: Optional recorded-dependency filter, including reexports.
    ///   - owner: Keeps generated predecessor code alive.
    ///   - onFailure: Thread-safe observer of callback and conversion errors.
    ///   - body: Synchronous callback with an initialized receiver and typed arguments.
    /// - Throws: Selection or preparation errors, or `NativeSwiftHookInstallationError` retaining partial publication and rollback outcomes.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func hookImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try await _hookImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Intercepts calls to this method through the selected imports.
    ///
    /// The callback runs on the calling thread. Use `proceed` before the callback returns. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func hookImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try await _hookImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Intercepts imports of a method whose callers must enter on `MainActor`.
    ///
    /// Background entry reports `wrongThread` and bypasses this callback before argument or receiver decoding. The callback stays synchronous and the failure observer must be thread-safe. Other rules match `hookImportedCalls`.
    @_transparent
    @unsafe @MainActor
    public func hookMainActorImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try await _hookMainActorImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Installs a synchronous `MainActor` callback for imports of this method in the selected images.
    ///
    /// A background call bypasses the callback and reports `wrongThread` to `onFailure`. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe @MainActor
    public func hookMainActorImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try await _hookMainActorImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    private nonisolated(nonsending) func installImportedMethodHook(
        in importer: ImageSelector,
        from provider: ImageSelector?,
        retaining owner: (any Sendable)?,
        prepared: (signature: SwiftHookSignature, handler: SwiftHookHandler)
    ) async throws -> NativeSwiftImportedFunctionHook {
        try requireOrdinaryCalls()
        let selection = try await type.resolver.swiftHookSelection(
            entry: entry,
            importer: importer,
            provider: provider
        )
        return try await SwiftHookRegistry.shared.register(
            selection: selection,
            signature: prepared.signature,
            handler: prepared.handler,
            codeOwner: owner
        )
    }

    @usableFromInline nonisolated(nonsending) func _hookImportedCalls<Result, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook {
        let prepared = try await prepareHook(
            requiresMainActor: false,
            onFailure: onFailure,
            body: body
        )
        return try await installImportedMethodHook(
            in: importer,
            from: provider,
            retaining: owner,
            prepared: prepared
        )
    }

    @usableFromInline @MainActor func _hookMainActorImportedCalls<Result, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook {
        let prepared = try await prepareHook(requiresMainActor: true, onFailure: onFailure) {
            (call: NativeSwiftMethodInvocation<Signature>, values: repeat each Argument) in
            let input = ObjCReplacementIsolatedValue(value: (call, (repeat each values)))
            return try MainActor.assumeIsolated {
                ObjCReplacementIsolatedValue(
                    value: try body(input.value.0, repeat each input.value.1)
                )
            }.value
        }
        return try await installImportedMethodHook(
            in: importer,
            from: provider,
            retaining: owner,
            prepared: prepared
        )
    }

}

extension NativeSwiftMethod {
    /// Intercepts async calls to this method through the selected imports.
    ///
    /// The callback and `proceed` share the incoming task's cancellation state and task-local values across suspension. Invalidating the hook lets active calls finish.
    ///
    /// If a callback error can't reach the caller through the native signature, the bridge preserves the last completed result or error. If `proceed` hasn't completed, the next implementation receives the original arguments.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func hookImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == (repeat each Argument) async throws(Failure) -> Result {
        try await _hookImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Intercepts async calls to this method through the selected imports.
    ///
    /// The callback and `proceed` run on the incoming task, including across suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func hookImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @Sendable (repeat each Argument) async throws(Failure) -> Result {
        try await _hookImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Intercepts `@concurrent` calls to this method through the selected imports.
    ///
    /// The callback and `proceed` run on the incoming task, including across suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func hookImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @concurrent (repeat each Argument) async throws(Failure) -> Result {
        try await _hookImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Intercepts `@concurrent` calls to this method through the selected imports.
    ///
    /// The callback and `proceed` run on the incoming task, including across suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func hookImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @Sendable @concurrent (repeat each Argument) async throws(Failure) -> Result
    {
        try await _hookImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    @usableFromInline nonisolated(nonsending) func _hookImportedCalls<Result, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @Sendable (NativeSwiftMethodInvocation<Signature>, repeat each Argument)
            async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook {
        let prepared = try await prepareAsyncHook(requiresMainActor: false, onFailure: onFailure) {
            (call: NativeSwiftMethodInvocation<Signature>, values: repeat each Argument) in
            try await body(call, repeat each values)
        }
        return try await installImportedMethodHook(
            in: importer,
            from: provider,
            retaining: owner,
            prepared: prepared
        )
    }

    /// Installs an async `MainActor` callback for imports of this method in the selected images.
    ///
    /// A background call bypasses the callback and reports `wrongThread` to `onFailure`. The callback resumes on `MainActor` after suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe @MainActor
    public func hookMainActorImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == (repeat each Argument) async throws(Failure) -> Result {
        try await _hookMainActorImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Installs an async `MainActor` callback for imports of this method in the selected images.
    ///
    /// A background call bypasses the callback and reports `wrongThread` to `onFailure`. The callback resumes on `MainActor` after suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe @MainActor
    public func hookMainActorImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @Sendable (repeat each Argument) async throws(Failure) -> Result {
        try await _hookMainActorImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Installs an async `MainActor` callback for imports of this `@concurrent` method in the selected images.
    ///
    /// A background call bypasses the callback and reports `wrongThread` to `onFailure`. The callback resumes on `MainActor` after suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe @MainActor
    public func hookMainActorImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @concurrent (repeat each Argument) async throws(Failure) -> Result {
        try await _hookMainActorImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    /// Installs an async `MainActor` callback for imports of this `@concurrent` method in the selected images.
    ///
    /// A background call bypasses the callback and reports `wrongThread` to `onFailure`. The callback resumes on `MainActor` after suspension. See <doc:SwiftMethodHooks>.
    @_transparent
    @unsafe @MainActor
    public func hookMainActorImportedCalls<Result, Failure: Error, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook
    where Signature == @Sendable @concurrent (repeat each Argument) async throws(Failure) -> Result
    {
        try await _hookMainActorImportedCalls(
            in: importer,
            from: provider,
            retaining: owner,
            onFailure: onFailure,
            body: body
        )
    }

    @usableFromInline @MainActor func _hookMainActorImportedCalls<Result, each Argument>(
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil,
        onFailure: @escaping @Sendable (any Error) -> Void,
        body:
            @escaping @MainActor @Sendable (
                NativeSwiftMethodInvocation<Signature>, repeat each Argument
            ) async throws -> Result
    ) async throws -> NativeSwiftImportedFunctionHook {
        let prepared = try await prepareAsyncHook(requiresMainActor: true, onFailure: onFailure) {
            (call: NativeSwiftMethodInvocation<Signature>, values: repeat each Argument) in
            let input = ObjCReplacementIsolatedValue(value: (call, (repeat each values)))
            let invoke:
                @MainActor @Sendable () async throws -> ObjCReplacementIsolatedValue<Result> = {
                    ObjCReplacementIsolatedValue(
                        value: try await body(input.value.0, repeat each input.value.1)
                    )
                }
            return try await invoke().value
        }
        return try await installImportedMethodHook(
            in: importer,
            from: provider,
            retaining: owner,
            prepared: prepared
        )
    }

}
