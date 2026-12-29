import Foundation

/// Finds native symbols and prepares functions and methods for invocation.
///
/// Use ``shared`` to reuse lookups across callers. Create a separate runtime when you need to clear one component's caches without affecting others. Each runtime retains the images in its caches. An image or symbol handle keeps its image loaded even after you clear those caches.
///
/// Overlapping lookups share search indexes. To reuse an index across a series of lookups, group them in ``prepare(_:)``. The runtime schedules index cleanup after one second without a lookup. Hooks, the image catalog, native call interfaces, and inferred Swift value conventions are shared across the process.
///
/// Use `resolve` to move search and preparation off the caller's executor, or `resolveAndWait` to wait on the calling thread. Bound Objective-C receiver callbacks and C++ virtual slot capture stay on the caller's executor. For image selection and address lifetime, see <doc:SymbolLookup>.
public final class ABIRuntime: Sendable {
    /// Independently removable caches owned by a runtime.
    public enum Cache: CaseIterable, Hashable, Sendable {
        /// Symbol indexes, parsed declarations, image acquisitions, and symbol lookup results.
        /// Removing this cache preserves prepared Swift calls and types.
        case symbolLookup
        /// Completed Swift function, member, and key-path resolutions.
        case swiftResolutions
        /// Resolved Swift type handles.
        case swiftTypes
    }

    /// A runtime whose completed resolutions are shared across callers in this process.
    public static let shared = ABIRuntime(resolver: .shared, resolutionCache: .shared)

    let resolver: SymbolResolver
    let swiftTypeCache = SwiftTypeCache()
    let swiftResolutionCache: SwiftResolutionCache

    /// Creates a runtime with independent resolution caches.
    ///
    /// Every runtime finds the same declarations. Create one when a component needs to release its own cached results and image leases with ``removeCachedResults()`` while other callers keep theirs. Swift type and function handles keep using the runtime that resolved them when they look up members or install hooks.
    public init() {
        let cache = SwiftResolutionCache()
        swiftResolutionCache = cache
        resolver = SymbolResolver(resolutionCache: cache)
    }

    init(resolver: SymbolResolver, resolutionCache: SwiftResolutionCache = SwiftResolutionCache()) {
        swiftResolutionCache = resolutionCache
        self.resolver = SymbolResolver(resolver.runtime, resolutionCache: resolutionCache)
    }

    /// Returns retained handles for matching loaded images.
    ///
    /// Images that unload before a loader reference is acquired are omitted. Automatic enumeration also omits images whose initializers on another thread currently prevent acquiring a reference. Later calls can include them without an unload/reload or explicit cache reset.
    /// - Parameter selector: The search scope; defaults to all available loaded images.
    /// - Returns: Retained matching images, or an empty array when none are available.
    /// - Throws: A catalog error, or imageUnavailable if an explicitly selected
    ///   registered image cannot currently be retained.
    public func resolveImagesAndWait(
        matching selector: ImageSelector = .automatic
    ) throws -> [NativeImage] {
        try resolver.runtime.images(matching: selector)
    }

    /// Returns matching loaded images without blocking the caller's executor.
    ///
    /// Enumeration follows the same rules as ``resolveImagesAndWait(matching:)``. Each returned handle retains its image.
    public func resolveImages(
        matching selector: ImageSelector = .automatic
    ) async throws -> [NativeImage] {
        try await NativePreparation.run { try self.resolveImagesAndWait(matching: selector) }
    }

    /// Finds a declaration, acquiring an explicitly selected image when permitted.
    ///
    /// Loaded-image definitions take precedence. Shared-cache local symbols are searched only when no loaded-image definition matches. Multiple distinct definitions at the selected level produce an ambiguity error.
    ///
    /// - Parameters:
    ///   - declaration: The source or exact name, language and required storage kind.
    ///   - selector: The image scope; defaults to all loaded images.
    ///   - loading: Whether an explicit target may be acquired and initialized.
    /// - Returns: A symbol retaining its containing image.
    /// - Throws: ``ABIResolutionError`` for unavailable images, missing or
    ///   ambiguous declarations, unsupported languages, or invalid storage.
    public func resolveAndWait(
        _ declaration: NativeDeclaration,
        in selector: ImageSelector = .automatic,
        loading: ImageLoadingPolicy = .ifNeeded
    ) throws -> ResolvedSymbol {
        try resolver.runtime.resolve(declaration, in: selector, loading: loading)
    }

    /// Resolves a requirement with aliases and ordered image fallback.
    ///
    /// A later scope is tried only when an image or declaration is absent. Found aliases must agree on the address and image generation.
    /// - Parameter request: The declarations and ordered image scopes to search.
    /// - Returns: The first found declaration's symbol, retaining its image.
    /// - Throws: The lookup failure; ambiguity and invalid storage stop fallback.
    public func resolveAndWait(_ request: NativeSymbolRequest) throws -> ResolvedSymbol {
        try resolver.runtime.resolve(request)
    }

    /// Resolves independent requirements, preserving input order and partial success.
    ///
    /// Retained images and working symbol indexes are reused within this batch. Results are independent; the batch is not an atomic snapshot of loader activity.
    /// - Parameter requests: Requirements to resolve, or an empty array.
    /// - Returns: One owned symbol or lookup error for each input requirement.
    public func resolveAndWait(
        _ requests: [NativeSymbolRequest]
    ) -> [Result<ResolvedSymbol, any Error>] {
        resolver.runtime.resolve(requests)
    }

    /// Finds a symbol without blocking the caller's executor.
    ///
    /// The search can load an explicitly selected image. The returned symbol keeps its image loaded. See <doc:SymbolLookup> for how the runtime handles multiple matches.
    public func resolve(
        _ declaration: NativeDeclaration,
        in selector: ImageSelector = .automatic,
        loading: ImageLoadingPolicy = .ifNeeded
    ) async throws -> ResolvedSymbol {
        try await NativePreparation.run {
            try self.resolveAndWait(declaration, in: selector, loading: loading)
        }
    }

    /// Searches for a symbol and its aliases in the requested image scopes.
    ///
    /// Lookup tries the next scope only when an image or declaration is absent. Conflicting aliases fail the lookup.
    public func resolve(_ request: NativeSymbolRequest) async throws -> ResolvedSymbol {
        try await NativePreparation.run { try self.resolveAndWait(request) }
    }

    /// Resolves a batch of requests and returns a result for each request in input order.
    ///
    /// A failed lookup leaves other results intact. The batch shares indexes across requests, but images can load or unload during the search.
    public func resolve(
        _ requests: [NativeSymbolRequest]
    ) async -> [Result<ResolvedSymbol, any Error>] {
        await NativePreparation.run { self.resolveAndWait(requests) }
    }

    /// Prepares typed handles using the synchronous lookup APIs.
    ///
    /// Run synchronous lookups inside `operation` to share indexes across the batch. The closure runs on a worker, where loading an image can also run its initializers.
    ///
    /// The runtime can reuse completed resolutions even if you discard the result. Preparing a function doesn't invoke it. See <doc:SymbolLookup#Cache-and-loader-lifetime> for index and cache lifetimes.
    ///
    /// - Parameter operation: Synchronous lookups to start before their results are needed.
    /// - Returns: The prepared value, which can be retained for later calls.
    /// - Throws: The operation's error. Failure does not disable later lookups.
    public func prepare<Value: Sendable>(
        _ operation: @escaping @Sendable (ABIRuntime) throws -> Value
    ) async throws -> Value {
        try await NativePreparation.run {
            try self.resolver.withCachedLookups { try operation(self) }
        }
    }

    /// Shares working lookup indexes across asynchronous preparation.
    ///
    /// The closure stays on the caller's actor and can access values that aren't `Sendable`. Use `await runtime.resolve(...)` inside the closure to move the search off that actor. Completed resolutions remain available outside the batch. See <doc:SymbolLookup#Cache-and-loader-lifetime>.
    ///
    /// - Parameters:
    ///   - isolation: The caller's actor isolation, inherited by default.
    ///   - operation: Related lookups to prepare in one batch.
    /// - Returns: The closure's result, in the caller's isolation domain.
    public func prepare<Value>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: (ABIRuntime) async throws -> Value
    ) async rethrows -> Value {
        try await resolver.withCachedLookups(isolation: isolation) {
            try await operation(self)
        }
    }

    /// Releases all of this runtime's removable caches.
    ///
    /// Existing handles remain valid. Use ``removeCachedResults(in:)`` to retain unselected caches.
    public func removeCachedResults() {
        removeCachedResults(in: Set(Cache.allCases))
    }

    /// Releases the selected caches.
    ///
    /// Removing `.symbolLookup` invalidates file-path acquisitions synchronously. Select it after changing a managed library file or symbolic link when subsequent lookups must use the new target without waiting for file notifications.
    ///
    /// Existing image, symbol, and callable handles remain valid, and in-progress resolutions may finish. Subsequent lookups rebuild only the removed caches. This does not clear state that belongs to the process: the call-interface cache, the native image catalog, and inferred Swift value conventions. Installed hooks stay in place.
    ///
    /// Use `[.symbolLookup]` to release search indexes while retaining prepared Swift calls and types.
    /// Passing an empty set leaves all caches intact.
    /// - Parameter caches: The caches to remove.
    public func removeCachedResults(in caches: Set<Cache>) {
        if caches.contains(.swiftResolutions) || caches.contains(.swiftTypes) {
            swiftResolutionCache.removeCachedResults(in: caches)
        }
        if caches.contains(.swiftTypes) { swiftTypeCache.removeCachedResults() }
        if caches.contains(.symbolLookup) { resolver.runtime.removeCachedResults() }
    }

}
