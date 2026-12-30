#include "MDPipe.h"
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

// Producer and lifecycle calls are outside the IO callback. The consumer
// makes a single try-lock attempt, never waits and never allocates memory.
struct MDPipe {
    os_unfair_lock lock;
    float data[MD_CAPACITY];
    size_t first, count;
    uint64_t generation, dropped, lastWrite, expiry;
    uint64_t writtenAt[MD_CAPACITY];
    uint64_t firstWrite, lastRead, expired, received, delivered, ticksPerMs;
    uint64_t ages[152], reads, oldest;
    _Atomic uint64_t silent, busy;
    bool active;
};

MDPipe *MDPipeCreate(void) {
    MDPipe *p = calloc(1, sizeof(*p));
    if (!p) return NULL;
    p->lock = (os_unfair_lock)OS_UNFAIR_LOCK_INIT;
    atomic_init(&p->silent, 0);
    atomic_init(&p->busy, 0);
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    p->ticksPerMs = 1000000ull * info.denom / info.numer;
    p->expiry = 150000000ull * info.denom / info.numer;
    return p;
}

void MDPipeDestroy(MDPipe *p) { free(p); }

uint64_t MDPipeBegin(MDPipe *p) {
    os_unfair_lock_lock(&p->lock);
    uint64_t generation = ++p->generation;
    if (!generation) generation = ++p->generation;
    p->active = true;
    p->first = p->count = p->dropped = 0;
    p->expired = p->received = p->delivered = p->reads = p->oldest = 0;
    p->firstWrite = p->lastWrite = p->lastRead = 0;
    memset(p->ages, 0, sizeof(p->ages));
    atomic_store_explicit(&p->busy, 0, memory_order_relaxed);
    atomic_store_explicit(&p->silent, 0, memory_order_relaxed);
    os_unfair_lock_unlock(&p->lock);
    return generation;
}

void MDPipeEnd(MDPipe *p, uint64_t generation) {
    os_unfair_lock_lock(&p->lock);
    if (p->generation == generation) {
        p->first = p->count = 0;
        p->active = false;
    }
    os_unfair_lock_unlock(&p->lock);
}

static void expire(MDPipe *p, uint64_t now) {
    if (p->count && now - p->lastWrite > p->expiry) {
        p->expired += p->count;
        p->dropped += p->count;
        p->first = p->count = 0;
    }
}

bool MDPipeWrite(MDPipe *p, uint64_t generation, const float *samples, size_t count) {
    if (!samples || !count) return false;
    os_unfair_lock_lock(&p->lock);
    if (!p->active || p->generation != generation) {
        os_unfair_lock_unlock(&p->lock);
        return false;
    }
    uint64_t now = mach_continuous_time();
    expire(p, now);
    if (!p->received) p->firstWrite = now;
    p->received += count;
    p->lastWrite = now;
    if (count > MD_CAPACITY) {
        p->dropped += count - MD_CAPACITY;
        samples += count - MD_CAPACITY;
        count = MD_CAPACITY;
    }
    if (p->count + count > MD_CAPACITY) {
        size_t old = p->count + count - MD_CAPACITY;
        p->first = (p->first + old) % MD_CAPACITY;
        p->count -= old;
        p->dropped += old;
    }
    size_t next = (p->first + p->count) % MD_CAPACITY;
    for (size_t n = 0; n < count; ++n) {
        float value = samples[n];
        p->writtenAt[next] = now;
        p->data[next] = !isfinite(value) ? 0.f : fmaxf(-1.f, fminf(1.f, value));
        if (++next == MD_CAPACITY) next = 0;
    }
    p->count += count;
    os_unfair_lock_unlock(&p->lock);
    return true;
}

void MDPipeRead(MDPipe *p, float *samples, size_t count) {
    size_t used = 0;
    if (os_unfair_lock_trylock(&p->lock)) {
        uint64_t now = mach_continuous_time();
        expire(p, now);
        used = count < p->count ? count : p->count;
        if (used) {
            uint64_t ms = (now - p->writtenAt[p->first]) / p->ticksPerMs;
            ++p->ages[ms < 151 ? ms : 151]; // final bin means >=151 ms
            if (ms > p->oldest) p->oldest = ms;
            ++p->reads;
            p->delivered += used;
            p->lastRead = now;
        }
        size_t tail = MD_CAPACITY - p->first;
        if (tail > used) tail = used;
        memcpy(samples, p->data + p->first, tail * sizeof(*samples));
        memcpy(samples + tail, p->data, (used - tail) * sizeof(*samples));
        p->first = (p->first + used) % MD_CAPACITY;
        p->count -= used;
        os_unfair_lock_unlock(&p->lock);
    } else {
        atomic_fetch_add_explicit(&p->busy, count, memory_order_relaxed);
    }
    if (used < count) {
        memset(samples + used, 0, (count - used) * sizeof(*samples));
        atomic_fetch_add_explicit(&p->silent, count - used, memory_order_relaxed);
    }
}

MDPipeStats MDPipeInspect(MDPipe *p) {
    os_unfair_lock_lock(&p->lock);
    expire(p, mach_continuous_time());
    MDPipeStats stats = {
        .queued = p->count, .dropped = p->dropped, .expired = p->expired,
        .silent = atomic_load_explicit(&p->silent, memory_order_relaxed),
        .busy = atomic_load_explicit(&p->busy, memory_order_relaxed),
        .generation = p->generation, .received = p->received, .delivered = p->delivered,
        .firstWrite = p->firstWrite, .lastWrite = p->lastWrite, .lastRead = p->lastRead,
        .ageCount = p->reads, .oldestMs = p->oldest
    };
    uint64_t ages[152];
    memcpy(ages, p->ages, sizeof(ages));
    os_unfair_lock_unlock(&p->lock);
    uint64_t cumulative = 0;
    for (unsigned i = 0; i < 152; ++i) {
        cumulative += ages[i];
        if (cumulative * 2 < stats.ageCount) stats.ageMedianMs = i + 1;
        if (cumulative * 100 < stats.ageCount * 95) stats.ageP95Ms = i + 1;
        else break;
    }
    return stats;
}
