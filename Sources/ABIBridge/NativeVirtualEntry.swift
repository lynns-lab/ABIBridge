import ABIBridgeCore

extension NativeVTable {
    /// Opens an absolute C++ vtable from a resolved data or vtable symbol and retains its image.
    ///
    /// Supply the byte offset of the first function slot from the symbol and the number of
    /// accessible slots in that subtable. The common Itanium primary table starts after
    /// two pointer-sized header words. Virtual bases and secondary tables can change that offset.
    /// The caller establishes the layout and readable extent of this table. Section bounds
    /// alone cannot distinguish adjacent tables.
    /// - Throws: An invalid count, a function symbol, or a range outside the containing section.
    @unsafe public convenience init(
        symbol: ResolvedSymbol,
        addressPointOffset: Int,
        entryCount: Int
    ) throws {
        let address = try unsafe symbol.virtualTableAddressPoint(
            byteOffset: addressPointOffset,
            entryCount: entryCount
        )
        try unsafe self.init(borrowing: address, entryCount: entryCount, retaining: symbol.image)
    }

    /// Selects the unique absolute slot pointing to a resolved implementation or adjustment thunk.
    ///
    /// Use this for images such as the dyld shared cache whose original fixups are unavailable.
    /// The caller supplies the target slot's authentication schema and keeps the table readable.
    /// Matching compares the expected encoding at each slot, without invoking or authenticating
    /// unrelated entries. ABIBridge dispatchers match their captured predecessor. Coordinate
    /// external writers during lookup and installation. The entry retains the implementation image.
    /// - Throws: An invalid implementation, no matching slot, or multiple matching slots.
    @unsafe public func entry(
        matching implementation: ResolvedSymbol,
        authentication: NativePointerAuthentication
    ) throws -> Entry {
        let index = try unsafe storage.withUnsafeBytes { bytes in
            try implementation.virtualEntryIndex(
                addressPoint: bytes.baseAddress!,
                entryCount: entryCount,
                key: authentication.keyCode,
                discriminator: authentication.discriminator,
                addressDiversity: authentication.addressDiversity
            )
        }
        return Entry(
            index: index,
            authentication: authentication,
            symbolName: implementation.linkageName,
            declaration: implementation.declaration,
            table: self,
            image: implementation.image
        )
    }

    /// One selected absolute entry, retaining its bounded table and metadata image. This describes a slot; capturing a callable reads its current contents.
    public struct Entry {
        /// The zero-based function-slot index from this table's address point.
        public let index: Int
        /// The function-pointer schema recorded in the original fixup or adapter.
        public let authentication: NativePointerAuthentication
        /// The original method or adjustment-thunk symbol, when metadata is available.
        public let symbolName: String?
        /// The source declaration used for named selection; nil for an explicit adapter entry. This does not identify an already replaced live target.
        public let declaration: NativeDeclaration?
        let table: NativeVTable
        let image: NativeImage?
    }

    /// Selects an entry by its qualified implementation declaration.
    ///
    /// Include argument types and qualifiers, such as `Example::Derived::value(int) const`. Selection reads the loaded image's original fixups and symbols, preserving secondary and covariant-return thunk identity and authentication. Existing hooks do not change selection.
    ///
    /// Use ``entry(at:authentication:)`` adapter metadata for stripped identities, missing files, ambiguous aliases, or unsupported layouts. The table bounds and receiver's subobject view remain caller responsibilities; the name does not establish class layout or a method signature.
    ///
    /// Search runs synchronously on the caller's thread and joins shared index preparation already in progress. Known null slots in the original image can still be selected by name. A live zero alone cannot identify a missing original entry.
    public nonisolated func resolveEntryAndWait(
        named name: String,
        using runtime: ABIRuntime = .shared
    ) throws -> Entry {
        let address = unsafe storage.withUnsafeBytes { UInt(bitPattern: $0.baseAddress!) }
        let result = try runtime.virtualEntry(
            named: name,
            addressPoint: address,
            entryCount: entryCount
        )
        return Entry(
            index: result.index,
            authentication: result.authentication,
            symbolName: result.symbol,
            declaration: .init(name: name, language: .cxx),
            table: self,
            image: result.image
        )
    }

    /// Selects a named entry without blocking the caller's executor.
    ///
    /// Original fixup and symbol lookup run on a worker and join shared index preparation already in progress. The table and its storage owner remain in the caller's isolation domain.
    public nonisolated(nonsending) func resolveEntry(
        named name: String,
        using runtime: ABIRuntime = .shared
    ) async throws -> Entry {
        let address = unsafe storage.withUnsafeBytes { UInt(bitPattern: $0.baseAddress!) }
        let count = entryCount
        let result = try await NativePreparation.run {
            try runtime.virtualEntry(named: name, addressPoint: address, entryCount: count)
        }
        return Entry(
            index: result.index,
            authentication: result.authentication,
            symbolName: result.symbol,
            declaration: .init(name: name, language: .cxx),
            table: self,
            image: result.image
        )
    }

    /// Selects a slot by index using the authentication schema supplied by the native adapter.
    ///
    /// Verify the table layout and authentication identity before calling the entry. Selection doesn't inspect the current target or infer its signature.
    @unsafe public func entry(
        at index: Int,
        authentication: NativePointerAuthentication
    ) throws -> Entry {
        guard index >= 0, index < entryCount else {
            throw NativeDispatchError.entryOutOfBounds(index: index, count: entryCount)
        }
        return Entry(
            index: index,
            authentication: authentication,
            symbolName: nil,
            declaration: nil,
            table: self,
            image: nil
        )
    }
}

extension ABIRuntime {
    func virtualEntry(
        named name: String,
        addressPoint: UInt,
        entryCount: Int
    ) throws -> RuntimeVirtualEntryResolution {
        try resolver.runtime.virtualEntry(
            named: name,
            addressPoint: addressPoint,
            entryCount: entryCount
        )
    }
}
