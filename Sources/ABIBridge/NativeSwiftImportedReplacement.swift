import ABIBridgeCore

/// A plan for replacing references to a Swift function or method in loaded callers.
///
/// Preparation captures previous entries without changing dispatch. Use `slots` to initialize replacement state, then call `install()`. Calls can arrive after the first pointer is published; changes across slots are not atomic.
///
/// Call `restore()` explicitly. Releasing the plan leaves pointers unchanged. Code images published or captured by a successful write, and additional code owners, remain retained for process lifetime so copied native pointers stay callable after restoration. Importing images remain retained while the plan exists.
///
/// Coordinate other writers and native code lifetimes. See <doc:SwiftImportedReplacements>.
public final class NativeSwiftImportedReplacement<Implementation> {
    /// The state of a slot when the plan last inspected it.
    public enum Status: Sendable {
        /// The slot still holds the original pointer captured during preparation.
        case prepared
        /// The slot holds the replacement installed by this plan.
        case installed
        /// The slot holds the original pointer again after installation.
        case restored
        /// The pointer write is no longer pending, but page protections still need repair.
        case restorationRequired
        /// The pointer differs from the one the plan expected to find.
        case displaced
        /// The plan couldn't read the pointer.
        case unreadable
    }
    /// One original importing reference and its latest operation results.
    public struct Slot {
        /// Address of the importing pointer, not its code target.
        public let address: UInt
        /// The entry captured during preparation, or `nil` for a null weak reference.
        public let original: Implementation?
        /// The state of the replacement when the slot was read.
        public let status: Status
        /// The result of the most recent installation attempt.
        public let mutation: NativePointerSlotMutation?
        /// The most recent attempt to restore the original pointer, including rollback after a failed installation.
        public let restoration: NativePointerSlotMutation?
        /// Latest attempt to repair protections left by a partial pointer operation.
        public let protectionRecovery: NativePointerSlotMutation?
    }
    private let storage: SwiftReplacementStorage
    private let originals: [Implementation?]
    init(storage: SwiftReplacementStorage, capture: (RuntimeImplementation) -> Implementation) {
        self.storage = storage
        originals = storage.snapshots().map { $0.original.map(capture) }
    }
    /// A snapshot of each import slot and its most recent operation results.
    public var slots: [Slot] {
        storage.snapshots().enumerated().map { index, slot in
            var current: UInt = 0
            let read = ABIReadMemory(slot.address, MemoryLayout<UInt>.size, &current)
            let status: Status
            if read.status != ABIMemoryReadComplete {
                status = .unreadable
            } else if slot.pending {
                status = current == slot.after ? .installed : .displaced
            } else if slot.needsRepair {
                status = .restorationRequired
            } else if slot.wasPublished {
                status = current == slot.before ? .restored : .displaced
            } else {
                status = current == slot.before ? .prepared : .displaced
            }
            return Slot(
                address: slot.address,
                original: originals[index],
                status: status,
                mutation: slot.mutation,
                restoration: slot.restoration,
                protectionRecovery: slot.protectionRecovery
            )
        }
    }
    /// Publishes the compiled replacement at the prepared references.
    ///
    /// The current pointer must still match the captured representation. A failure attempts to restore earlier writes and preserves both outcomes in `slots`. Restore outstanding writes before installing this plan again. The replacement must match Swift context, argument/result lowering, ownership, and isolation. Matching Swift metatypes alone do not prove this.
    /// - Throws: `NativeSwiftReplacementError` with the failed slot indexes.
    @unsafe public func install() throws { try storage.install() }

    /// Restores the original pointers in slots that still hold this plan's replacement.
    ///
    /// A different pointer is left untouched. A comparison cannot detect another writer changing a pointer and then changing it back.
    ///
    /// - Throws: ``NativeSwiftReplacementError`` if restoration fails. Inspect ``slots`` for partial writes or protection errors before retrying.
    public func restore() throws { try storage.restore() }
}

extension NativeSwiftImportedReplacement: @unchecked Sendable where Implementation: Sendable {}

extension SymbolResolver {
    /// Captures callers' references to `target` before installing `replacement`.
    func prepareSwiftImportReplacementAndWait(
        target: SwiftEntry,
        replacement: SwiftEntry,
        importer: ImageSelector,
        provider: ImageSelector?,
        owner: (any Sendable)?
    ) throws -> SwiftReplacementStorage {
        let selection = try RuntimeImportedFunctionSelection(
            resolver: self.runtime,
            declaration: target.declaration,
            symbols: target.importedSymbols,
            importer: importer,
            provider: provider
        )
        return try SwiftReplacementStorage(
            slots: selection.references.map { (UInt($0.address), $0.authentication!) },
            replacement: replacement,
            retaining: selection,
            codeOwner: owner
        )
    }
}

extension NativeSwiftFunction {
    // Swift 6.4.4 mismanages async task allocations when a same-type requirement
    // decomposes Signature into a parameter pack. Transparent entry thunks keep
    // that requirement out of the implementation frame, including in Debug builds.

    /// Prepares compiled Swift replacement at references in loaded importing images.
    ///
    /// Search and capture run on a worker. The AndWait counterpart prepares the same uninstalled plan synchronously on the caller's thread.
    ///
    /// The receiver is the source declaration to select; `replacement` is an already resolved compiled entry with an exact compatible Swift ABI. Neither preparation nor installation loads importing images. Direct, inlined or specialized calls bypassing those references are unaffected. Same-image references require interposable linking of that image.
    /// - Parameters:
    ///   - replacement: Compiled code, not a capturing Swift closure.
    ///   - importer: Explicit scope of images containing references to change.
    ///   - provider: Optional filter on the dependency recorded in each binding.
    ///   - owner: Additional lifetime owner for previously generated code outside
    ///     loader images. Keep such code alive yourself if no owner is supplied.
    /// - Returns: A plan whose typed originals are available before publication.
    /// - Throws: Declaration, image, import metadata or capture errors.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Prepares an uninstalled imported-function replacement synchronously on the caller's thread.
    ///
    /// The selected images must already be loaded. Call `install()` on the returned plan to change dispatch. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on a worker without installing the replacement.
    ///
    /// The original signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// The original signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on a worker without installing the replacement.
    ///
    /// The replacement signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// The replacement signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on a worker without installing the replacement.
    ///
    /// Both signatures are `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// Both signatures are `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftFunction<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    @usableFromInline func _prepareImportedReplacementAndWait<ReplacementSignature>(
        with replacement: NativeSwiftFunction<ReplacementSignature>,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>> {
        guard !isGeneric, !replacement.isGeneric else {
            throw ABIResolutionError.unsupportedDeclaration(
                "Generic imported replacement requires a polymorphic replacement contract; use direct invocation."
            )
        }
        try requireReplacement(replacement)
        let storage = try resolver.prepareSwiftImportReplacementAndWait(
            target: entry,
            replacement: replacement.entry,
            importer: importer,
            provider: provider,
            owner: owner
        )
        return NativeSwiftImportedReplacement(storage: storage) {
            NativeSwiftFunctionImplementation(self, $0)
        }
    }

    @usableFromInline
    nonisolated(nonsending) func _prepareImportedReplacement<ReplacementSignature>(
        with replacement: NativeSwiftFunction<ReplacementSignature>,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftFunctionImplementation<Signature>> {
        try await NativePreparation.run { [self] in
            try _prepareImportedReplacementAndWait(
                with: replacement,
                in: importer,
                from: provider,
                retaining: owner
            )
        }
    }
}

extension NativeSwiftMethod {
    /// Prepares replacement of references to a concrete Swift member implementation.
    ///
    /// This changes importing pointers, not a class's metadata dispatch table. The replacement must have the same physical receiver/context and ownership contract as the original member. Slot originals use this member's receiver plan, including mutating/consuming behavior selected at lookup. Other scope and lifetime requirements match function preparation.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// The original method and replacement must accept the same receiver. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on a worker without installing the replacement.
    ///
    /// The original signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// The original signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on a worker without installing the replacement.
    ///
    /// The replacement signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// The replacement signature is `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on a worker without installing the replacement.
    ///
    /// Both signatures are `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public nonisolated(nonsending) func prepareImportedReplacement<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try await _prepareImportedReplacement(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    /// Captures references in the selected images on the calling thread without installing the replacement.
    ///
    /// Both signatures are `@Sendable`. See <doc:SwiftImportedReplacements> for ABI and lifetime requirements.
    @_transparent
    @unsafe
    public func prepareImportedReplacementAndWait<
        Result,
        Failure: Error,
        ReplacementFailure: Error,
        each Argument
    >(
        with replacement: NativeSwiftMethod<
            @Sendable (repeat each Argument) throws(ReplacementFailure) -> Result
        >,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>>
    where Signature == @Sendable (repeat each Argument) throws(Failure) -> Result {
        try _prepareImportedReplacementAndWait(
            with: replacement,
            in: importer,
            from: provider,
            retaining: owner
        )
    }

    @usableFromInline func _prepareImportedReplacementAndWait<ReplacementSignature>(
        with replacement: NativeSwiftMethod<ReplacementSignature>,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>> {
        try requireOrdinaryCalls()
        try requireReplacement(replacement)
        let storage = try type.resolver.prepareSwiftImportReplacementAndWait(
            target: entry,
            replacement: replacement.entry,
            importer: importer,
            provider: provider,
            owner: owner
        )
        return NativeSwiftImportedReplacement(storage: storage) {
            NativeSwiftMethodImplementation(self, $0)
        }
    }

    @usableFromInline
    nonisolated(nonsending) func _prepareImportedReplacement<ReplacementSignature>(
        with replacement: NativeSwiftMethod<ReplacementSignature>,
        in importer: ImageSelector,
        from provider: ImageSelector? = nil,
        retaining owner: (any Sendable)? = nil
    ) async throws -> NativeSwiftImportedReplacement<NativeSwiftMethodImplementation<Signature>> {
        try await NativePreparation.run { [self] in
            try _prepareImportedReplacementAndWait(
                with: replacement,
                in: importer,
                from: provider,
                retaining: owner
            )
        }
    }
}
