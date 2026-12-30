#pragma once
#include "MDPipe.h"
#include <CoreFoundation/CoreFoundation.h>

enum { MD_SELECTOR = 'mdp1', MD_STATS = 'mds1', MD_BEGIN = 1, MD_AUDIO = 2, MD_END = 3, MD_KEEPALIVE = 4 };
typedef struct {
    uint64_t session;
    uint32_t command, count;
} MDHeader;
_Static_assert(sizeof(MDHeader) == 16, "PCM message layout");

// Native endian. Marshal CFData as a CFPropertyList so HAL can transfer it
// across processes. No pointer or application-owned memory crosses the ABI.
static inline CFDataRef MDMessage(uint32_t command, uint64_t session, const float *samples, size_t count) {
    if (!session || count > MD_CAPACITY || (count && !samples)) return NULL;
    MDHeader header = {session, command, (uint32_t)count};
    CFMutableDataRef bytes = CFDataCreateMutable(NULL, sizeof(header) + count * sizeof(float));
    if (bytes) {
        CFDataAppendBytes(bytes, (const UInt8 *)&header, sizeof(header));
        if (count) CFDataAppendBytes(bytes, (const UInt8 *)samples, count * sizeof(float));
    }
    return bytes;
}
