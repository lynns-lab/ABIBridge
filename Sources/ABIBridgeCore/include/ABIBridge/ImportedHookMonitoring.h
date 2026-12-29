#ifndef ABIBRIDGE_IMPORTED_HOOK_MONITORING_H
#define ABIBRIDGE_IMPORTED_HOOK_MONITORING_H
#include <ABIBridge/ImportedHooks.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ABIImportedHookMonitor ABIImportedHookMonitor;
typedef struct ABIImportedImageList ABIImportedImageList;
enum { ABIImportedImageInstalled = 0, ABIImportedImageNoMatch = 1, ABIImportedImageFailed = 2, ABIImportedImageRemoved = 3 };
/// Fields are borrowed from the image-update callback or owning snapshot. A failed installation may carry a hook with per-slot partial effects.
typedef struct {
    ABIImageInfo image;
    int32_t state;
    ABIImportedHook *hook;
    const ABIResolutionFailure *failure;
} ABIImportedImageUpdate;
typedef void (*ABIImportedImageHandler)(void *context, ABIImportedImageUpdate update);

/// Applies a callback asynchronously to matching images as they load.
///
/// Both handlers are required. `onImageUpdate` reports installation and removal for each image. The failure handler reports invocation errors. Updates can arrive before this call returns.
///
/// Neither scope loads missing images. An explicit scope can name an unloaded image. Installation waits until the image can be retained and can miss constructors or short-lived loads.
///
/// Context ownership follows `ABIInstallImportedFunctionHook`. Preparation failure returns null and an owned failure.
ABIImportedHookMonitor *ABIMonitorImportedFunction(const ABIDeclaration *, ABIImageSelector importer,
    const ABIImageSelector *provider, const ABIValueType *result, const ABIValueType *const *parameters,
    size_t count, void *context, ABIImportedCallback, ABIImportedFailureHandler,
    ABIImportedImageHandler onImageUpdate, ABIImportedContextRelease, ABIResolutionFailure **error);
/// Stops observation and disables new callback entries without waiting for loader work or in-flight calls. Pending preparation may publish an inert pass-through entry before retiring. Published image/code leases remain process-lived, following the ordinary imported-hook lifetime contract.
void ABIInvalidateImportedHookMonitor(ABIImportedHookMonitor *);
void ABIReleaseImportedHookMonitor(ABIImportedHookMonitor *);
/// Copies the latest result for each observed image.
///
/// An invalidated monitor keeps its final snapshot. A hook can become inactive or displaced after the copy. Release the snapshot with `ABIReleaseImportedImageList`.
ABIImportedImageList *ABIImportedHookMonitorCopyImages(const ABIImportedHookMonitor *);
size_t ABIImportedImageListGetCount(const ABIImportedImageList *);
ABIImportedImageUpdate ABIImportedImageListGetImage(const ABIImportedImageList *, size_t index);
void ABIReleaseImportedImageList(ABIImportedImageList *);

#ifdef __cplusplus
}
#endif
#endif
