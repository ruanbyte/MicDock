#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#define MD_DEVICE_UID "local.micdesk.input.mono"
enum { MD_SAMPLE_RATE = 48000, MD_CAPACITY = 4800 };
typedef struct MDPipe MDPipe;
// Read-only counters. Reset per reader/writer generation. Never expose PCM.
typedef struct {
    uint64_t queued, dropped, silent, expired, busy, received, delivered, generation;
    uint64_t firstWrite, lastWrite, lastRead;
    // Age of the first available sample at each successful driver read.
    uint64_t ageCount, ageMedianMs, ageP95Ms, oldestMs;
} MDPipeStats;

MDPipe *MDPipeCreate(void);
void MDPipeDestroy(MDPipe *);
uint64_t MDPipeBegin(MDPipe *);
void MDPipeEnd(MDPipe *, uint64_t generation);
bool MDPipeWrite(MDPipe *, uint64_t generation, const float *samples, size_t count);
void MDPipeRead(MDPipe *, float *samples, size_t count);
MDPipeStats MDPipeInspect(MDPipe *);

// Client-side HAL calls. Never included in the driver executable.
uint32_t MDLocateInput(void);
bool MDInputHasClients(uint32_t device);
bool MDInputBegin(uint32_t device, uint64_t session);
bool MDInputSend(uint32_t device, uint64_t session, const float *samples, size_t count);
bool MDInputEnd(uint32_t device, uint64_t session);
bool MDInputInspect(uint32_t device, MDPipeStats *stats);
bool MDInputKeepAlive(uint32_t device, uint64_t session);
