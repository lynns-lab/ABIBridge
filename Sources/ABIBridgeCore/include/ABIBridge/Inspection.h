#ifndef ABIBRIDGE_INSPECTION_H
#define ABIBRIDGE_INSPECTION_H

#include <ABIBridge/Memory.h>
#include <ABIBridge/PointerSearch.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// An owned immutable catalog snapshot. Release it with ABIReleaseImageList. Snapshot entries describe loads but do not keep those images loaded.
typedef struct ABIImageList ABIImageList;
/// An owned lifetime lease for one image generation.
typedef struct ABIImageLease ABIImageLease;
/// An owned resolver reference. Independent runtimes have independent caches.
typedef struct ABISymbolRuntime ABISymbolRuntime;
/// An owned immutable symbol that keeps its implementation image loaded.
typedef struct ABIResolvedSymbol ABIResolvedSymbol;
/// An owned failure with an immutable category and UTF-8 message.
typedef struct ABIResolutionFailure ABIResolutionFailure;
/// A failure category, including unknown future codes.
typedef int32_t ABIFailureCode;
/// Creates an owned failure, copying a nonnull UTF-8 message. Native callback errors may use ABIFailureOther or a more specific category below.
ABIResolutionFailure *ABICreateResolutionFailure(ABIFailureCode code, const char *message);
/// An owned, immutable lazy-library diagnostic snapshot. Strings are copied.
typedef struct ABILazyLibraryList ABILazyLibraryList;

/// Optional diagnostic Boolean values. Unknown is distinct from false.
typedef int32_t ABIDiagnosticBoolean;
enum { ABIDiagnosticUnknown = -1, ABIDiagnosticFalse = 0, ABIDiagnosticTrue = 1 };
/// Copied scalar fields and strings borrowed from the owning lazy-library list.
typedef struct {
    uint64_t commandOffset;
    /// Null if the recorded path is unreadable.
    const char *path;
    ABIDiagnosticBoolean isOptional;
    ABIDiagnosticBoolean areSymbolsPrebound;
    /// Unknown for file snapshots; a live observation does not synchronize with dyld.
    ABIDiagnosticBoolean isInitialized;
    /// True for a readable symbol array, including an empty array.
    ABIDiagnosticBoolean symbolsAvailable;
    size_t symbolCount;
} ABILazyLibraryInfo;
/// Names borrowed from the owning list. Both are null for an unreadable string. A decoded name is not a resolved symbol or callable-signature guarantee.
typedef struct { const char *name; const char *rawName; } ABILazySymbolInfo;

/// Copies lazy library metadata for one loaded image generation.
///
/// The call retains the image while reading it. The result owns the copied data and can outlive the image. No library is loaded. Unreadable fields stay unknown and the reader skips mutable binding chains.
///
/// On failure, returns null and supplies an owned failure. Success clears `*error`. Release any previous error before reusing the output.
ABILazyLibraryList *ABICopyLazyLibrariesForImage(uint64_t generation, ABIResolutionFailure **error);
/// Copies metadata from a thin Mach-O file; fat files are not accepted. Path is non-null, null-terminated UTF-8. File state never establishes live initialization. Error ownership follows ABICopyLazyLibrariesForImage.
ABILazyLibraryList *ABICopyLazyLibrariesInFile(const char *path, ABIResolutionFailure **error);
/// Requires a non-null live list. Read operations on the same list may run concurrently.
size_t ABILazyLibraryListGetCount(const ABILazyLibraryList *list);
/// Requires index < count. Returned strings live until the list is released.
ABILazyLibraryInfo ABILazyLibraryListGetLibrary(const ABILazyLibraryList *list, size_t index);
/// Requires valid library/symbol indexes and an available symbol array.
ABILazySymbolInfo ABILazyLibraryListGetSymbol(const ABILazyLibraryList *list, size_t libraryIndex, size_t symbolIndex);
/// Releases a snapshot and its strings. Null is accepted; do not race with reads.
void ABIReleaseLazyLibraryList(ABILazyLibraryList *list);

/// A description of one image load. Copying this value does not retain an image. Strings and addresses are borrowed; their owners are documented by each getter.
typedef struct {
    /// In-process address of the Mach-O header.
    uintptr_t header;
    /// Displacement applied to link-time virtual addresses.
    intptr_t slide;
    /// Process-local load identity. A later load receives a new generation.
    uint64_t generation;
    /// LC_UUID bytes, or zero bytes when the image has no UUID.
    uint8_t uuid[16];
    /// Null-terminated path borrowed from the snapshot or resolved symbol.
    const char *path;
} ABIImageInfo;

/// Source-language values for ABIResolveSymbol.
typedef int32_t ABILanguage;
enum {
    ABILanguageSwift = 0,
    /// Objective-C source declarations report ABIFailureUnsupportedDeclaration.
    /// Exact symbol spellings are accepted. Use ObjectiveCInvocation.h or the
    /// Swift request API to resolve methods by selector.
    ABILanguageObjectiveC = 1,
    ABILanguageC = 2,
    ABILanguageCXX = 3
};
/// Required storage kind. A symbol in an incompatible section is not returned.
typedef int32_t ABISymbolKind;
enum { ABISymbolFunction = 0, ABISymbolData = 1, ABISymbolVTable = 2 };
/// Image search scope. Framework names omit ".framework"; paths identify executables; install names use dyld spelling, including @rpath. Automatic scope searches loaded images only. The operation controls acquisition.
typedef int32_t ABIImageScope;
enum { ABIImageAutomatic = 0, ABIImageFramework = 1, ABIImagePath = 2, ABIImageInstallName = 3 };
/// Explicit scopes may load by default. Automatic scope only searches loaded images.
typedef int32_t ABIImageLoadingPolicy;
enum { ABIImageLoadIfNeeded = 0, ABIImageLoadedOnly = 1 };
/// Failure categories. Preserve the message for declaration-specific detail. Callers should handle unknown future categories as unspecified failures.
enum {
    ABIFailureImageUnavailable = 1, ABIFailureImageNotLoaded = 2,
    ABIFailureDeclarationNotFound = 3, ABIFailureAmbiguousDeclaration = 4,
    ABIFailureSignatureMismatch = 5, ABIFailureUnsupportedDeclaration = 6,
    ABIFailureMetadataUnavailable = 7, ABIFailureImageChanged = 8,
    ABIFailureInvalidAddress = 9, ABIFailureInvalidRequest = 10,
    ABIFailureOther = 11, ABIFailureImageLoadFailed = 12, ABIFailureAmbiguousImage = 13,
    ABIFailureHookDisplaced = 14, ABIFailureWrongThread = 15
};

/// Name representation, independent of declaration language. Linker spelling adds one Mach-O underscore; literal Mach-O spelling is used unchanged.
typedef int32_t ABINameForm;
enum { ABINameSource = 0, ABINameLinker = 1, ABINameMachO = 2 };

/// One declaration. The name is null-terminated UTF-8. Initialize all fields, or zero-initialize for source-level spelling before assigning other fields.
typedef struct {
    const char *name;
    ABILanguage language;
    ABISymbolKind kind;
    ABINameForm nameForm;
} ABIDeclaration;
/// One image scope, using the ABIImage constants and selector spelling.
typedef struct {
    ABIImageScope scope;
    const char *selector;
} ABIImageSelector;
/// A symbol request with alternative names, ordered fallback declarations, and image scopes.
///
/// Initialize all fields or zero-initialize the request. An empty scope list matches nothing. Keep the arrays and strings alive until `ABIResolveSymbol` or `ABIResolveSymbols` returns. Each array pointer may be null only when its count is zero.
typedef struct {
    ABIDeclaration declaration;
    const ABIDeclaration *alternatives;
    size_t alternativeCount;
    const ABIImageSelector *imageScopes;
    size_t imageScopeCount;
    const ABIDeclaration *fallbacks;
    size_t fallbackCount;
    /// ABIImageLoadIfNeeded (zero) or ABIImageLoadedOnly.
    ABIImageLoadingPolicy loading;
} ABISymbolRequest;
/// Exactly one owned symbol or failure for one input request. Release each non-null field with its matching release function.
typedef struct {
    ABIResolvedSymbol *symbol;
    ABIResolutionFailure *failure;
} ABISymbolResult;

/// Resolves requests independently and writes the results in input order.
///
/// Keep the runtime and both arrays alive throughout the call. Both arrays must have `count` elements and may be null when `count` is zero. Release old output references before reusing the array.
///
/// The resolver tries the primary declaration and aliases in each scope. Missing aliases are allowed. All matches in a scope must agree on the address and image generation. If no scope matches, each fallback searches the same scopes in order until one succeeds.
///
/// Only a missing image or declaration advances the search. Invalid fields, ambiguity, and storage mismatches fail that request alone. Requests can share image lookups, but the loader can change during the batch.
void ABIResolveSymbols(
    ABISymbolRuntime *runtime, const ABISymbolRequest *requests, size_t count,
    ABISymbolResult *results);

/// Copies the current catalog. The caller releases a non-null result with ABIReleaseImageList. Returns null if the catalog/callback image cannot be initialized and retained; this operation has no detailed failure output.
ABIImageList *ABICopyLoadedImages(void);
/// Returns the entry count. The list must be non-null and remain alive.
size_t ABIImageListGetCount(const ABIImageList *list);
/// Process-local catalog revision, changed by both image additions and removals. Equal revisions describe the same captured loads, not unchanged file contents. Requires a non-null live list.
uint64_t ABIImageListGetRevision(const ABIImageList *list);
/// Copies an entry. The non-null list must remain alive, and index must be less than its count. The returned path remains valid until the list is released. The image itself may unload; acquire a lease before using its addresses.
ABIImageInfo ABIImageListGetImage(const ABIImageList *list, size_t index);
/// Releases a snapshot and its path strings. Null is accepted.
void ABIReleaseImageList(ABIImageList *list);

/// Keeps an existing image generation loaded until you call `ABIReleaseImageLease`.
///
/// The executable and dyld shared-cache images already live for the life of the process. Other images need a loader reference. This call returns null if the generation disappeared or the reference is unavailable, including while another thread runs initializers. It never loads a missing image.
ABIImageLease *ABIAcquireImageLease(uint64_t generation);
/// Releases one lease. Null is accepted. The loader/runtime decides whether the image can physically unload when the last reference is released.
void ABIReleaseImageLease(ABIImageLease *lease);

/// Creates an owned independent resolver. Release it with ABIReleaseSymbolRuntime.
ABISymbolRuntime *ABICreateSymbolRuntime(void);
/// Acquires an owned reference to the resolver shared with ABIRuntime.shared. Release every acquired reference, even if two references have equal addresses.
ABISymbolRuntime *ABICopySharedSymbolRuntime(void);
/// Releases an acquired non-null runtime reference. Existing symbol handles remain valid. Do not race release of a reference with operations using it.
void ABIReleaseSymbolRuntime(ABISymbolRuntime *runtime);
/// Clears cached results on a live non-null runtime. Existing symbols remain valid. Resolution and cache clearing may be performed concurrently.
void ABISymbolRuntimeRemoveCachedResults(ABISymbolRuntime *runtime);

/// Resolves a single symbol using the search order of `ABIResolveSymbols`.
///
/// Keep `runtime`, `request`, and the request's arrays and strings alive during the call. Both input pointers must be non-null. Select `ABIImageAutomatic` to search loaded images. An empty scope list matches nothing.
///
/// For source names, omit the Mach-O underscore in C and use source declarations in Swift and C++. `ABINameLinker` adds one underscore, even if the name starts with one. `ABINameMachO` uses the literal spelling. Each declaration specifies its own language, storage kind, and name form.
///
/// Automatic scope ignores its selector. Framework, path, and install-name scopes require one and can load and initialize the image under `ABIImageLoadIfNeeded`. Relative install names resolve from the image containing the native loader call. An invalid category or missing selector reports `ABIFailureInvalidRequest`. A loading failure preserves the dyld message and stops fallback. Initialization can have side effects even if lookup later fails.
///
/// Success returns an owned symbol and clears `*error`. Failure returns null and supplies an owned failure. Pass null for `error` to omit failure details. Release any earlier error before reusing the output. The symbol doesn't establish a function signature or the lifetime of a pointee.
ABIResolvedSymbol *ABIResolveSymbol(
    ABISymbolRuntime *runtime, const ABISymbolRequest *request,
    ABIResolutionFailure **error);

/// Resolves a C++ vtable by qualified type name, such as "Example::Renderer". Scope, errors, ownership, and lifetime follow ABIResolveSymbol. The typeName string must remain valid for the call and omits the demangler's descriptive prefix. The result is the symbol base; no address-point offset is inferred.
ABIResolvedSymbol *ABIResolveCXXVTable(
    ABISymbolRuntime *runtime, const char *typeName,
    ABIImageSelector scope, ABIImageLoadingPolicy loading, ABIResolutionFailure **error);

/// Returns another owned reference to the same symbol.
///
/// Keep the non-null input alive during the call. Concurrent retains are allowed. Call `ABIReleaseResolvedSymbol` once for each owned reference, even if the pointers compare equal.
ABIResolvedSymbol *ABIRetainResolvedSymbol(ABIResolvedSymbol *symbol);
/// Releases a non-null owned symbol and its image reference. A copied handle pointer is borrowed, not another owned reference. Do not race final release with operations using the same symbol.
void ABIReleaseResolvedSymbol(ABIResolvedSymbol *symbol);
/// Returns the non-null unsigned address borrowed from a live non-null symbol. Keep the symbol or an independent image lease alive while using the address. Calling code at this address additionally requires the actual native ABI and any function-pointer authentication required by the calling convention.
const void *ABIResolvedSymbolGetAddress(const ABIResolvedSymbol *symbol);
/// Returns an ABISymbol kind for a live non-null symbol. This describes the validated storage; it does not establish a native function signature.
ABISymbolKind ABIResolvedSymbolGetKind(const ABIResolvedSymbol *symbol);
/// Returns the ABILanguage value supplied by the symbol's declaration. This is caller-selected metadata, not an inferred calling convention.
ABILanguage ABIResolvedSymbolGetLanguage(const ABIResolvedSymbol *symbol);
/// Copies image identity into non-null output storage. The symbol must be live and non-null. The path is borrowed from the symbol until it is released, even when an independent image lease keeps the underlying image loaded.
void ABIResolvedSymbolGetImage(const ABIResolvedSymbol *symbol, ABIImageInfo *image);

/// Returns the category of a live non-null failure.
ABIFailureCode ABIResolutionFailureGetCode(const ABIResolutionFailure *error);
/// Returns a UTF-8 message borrowed until the live non-null failure is released. Copy the message if it needs to outlive the failure handle.
const char *ABIResolutionFailureGetMessage(const ABIResolutionFailure *error);
/// Releases an owned failure. Null is accepted.
void ABIReleaseResolutionFailure(ABIResolutionFailure *error);

#ifdef __cplusplus
}
#endif
#endif
