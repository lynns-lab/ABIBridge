/// A symbol to find, its alternative names, and the images to search.
///
/// The runtime searches each scope for the primary name and its aliases. Within the first matching scope, all matches must identify the same address in the same load of an image. Missing aliases are allowed.
///
/// If no scope matches, the runtime searches the same scopes for each fallback in order. The first match wins. Errors other than a missing image or declaration stop the search.
public struct NativeSymbolRequest: Sendable, Hashable {
    /// The preferred declaration and the identity used in missing-symbol errors.
    public let declaration: NativeDeclaration
    /// Other spellings accepted only when their resolved addresses agree.
    public let alternatives: [NativeDeclaration]
    /// Declarations tried in order only if the primary and all aliases are absent.
    ///
    /// The first successful candidate wins; later candidates are not resolved.
    public let fallbacks: [NativeDeclaration]
    /// Scopes tried in order. An empty array matches no images.
    public let imageScopes: [ImageSelector]
    /// Acquisition policy for explicit scopes; automatic scope stays loaded-only.
    public let loading: ImageLoadingPolicy

    /// Describes a requirement without loading code.
    ///
    /// - Parameters:
    ///   - declaration: The preferred declaration, using a source-level or exact name.
    ///   - alternatives: Additional declarations for the same symbol.
    ///   - fallbacks: Ordered candidates resolved lazily after primary/alias absence.
    ///   - imageScopes: Ordered scopes; defaults to all loaded images.
    ///   - loading: Acquisition policy for explicit scopes; constructing the request is inert.
    public init(
        _ declaration: NativeDeclaration,
        alternatives: [NativeDeclaration] = [],
        fallbacks: [NativeDeclaration] = [],
        in imageScopes: [ImageSelector] = [.automatic],
        loading: ImageLoadingPolicy = .ifNeeded
    ) {
        self.declaration = declaration
        self.alternatives = alternatives
        self.fallbacks = fallbacks
        self.imageScopes = imageScopes
        self.loading = loading
    }
}
