#ifndef ABIBRIDGE_MEMORY_H
#define ABIBRIDGE_MEMORY_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Outcome of a bounded current-process read.
typedef int32_t ABIMemoryReadStatus;
enum {
    ABIMemoryReadComplete = 0,
    ABIMemoryReadInvalidRange = 1,
    ABIMemoryReadFailed = 2,
    ABIMemoryReadPartial = 3
};

/// A copied prefix and the reason reading stopped.
typedef struct ABIMemoryReadResult {
    /// One of the ABIMemoryRead constants.
    ABIMemoryReadStatus status;
    /// Bytes successfully copied from the beginning of the requested range.
    size_t byteCount;
    /// Original kern_return_t, or zero when no OS error occurred.
    int32_t systemError;
} ABIMemoryReadResult;

/// Copies a range of bytes in the current process.
///
/// Supply a writable destination of at least `byteCount` bytes that doesn't overlap the source. A zero-length read succeeds without accessing either address. A nonempty range that wraps or a null destination for a nonempty read is invalid.
///
/// Reading stops at the first failed page. Use only the prefix whose size the result reports. The remaining destination bytes are unspecified.
///
/// Synchronize with writers if you need a consistent snapshot. A successful read doesn't prove object validity, ownership, or continued readability.
ABIMemoryReadResult ABIReadMemory(uintptr_t address, size_t byteCount, void *destination);

#ifdef __cplusplus
}
#endif

#endif
