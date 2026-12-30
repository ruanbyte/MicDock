// MicDesk's in-process test host and a future system HAL host load the same
// fixed-format plug-in. No HAL client calls, files, sockets or device control.
#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>
#include "MDWire.h"

enum { Plugin = kAudioObjectPlugInObject, Device = 2, Stream = 3, Period = 16384 };
typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInIOCycleInfo Cycle;
typedef AudioServerPlugInClientInfo Client;

static AudioServerPlugInDriverInterface methods;
static AudioServerPlugInDriverInterface *interface = &methods;
static AudioServerPlugInHostRef host;
static _Atomic UInt32 refs = 1, clients;
static _Atomic bool active = true;
static _Atomic UInt64 epoch, seed;
static double ticksPerFrame;
static MDPipe *pipeState;
static os_unfair_lock lifecycle = OS_UNFAIR_LOCK_INIT;
static uint64_t generation, writer, lastMessage, reclaimAfter;
static pid_t owner;

// Fixed IDs do not depend on the chosen physical microphone.
static const AudioStreamBasicDescription mono = {
    .mSampleRate = MD_SAMPLE_RATE, .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = sizeof(float), .mFramesPerPacket = 1,
    .mBytesPerFrame = sizeof(float), .mChannelsPerFrame = 1, .mBitsPerChannel = 32
};
static const AudioServerPlugInCustomPropertyInfo properties[] = {
    { MD_SELECTOR, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList, kAudioServerPlugInCustomPropertyDataTypeNone },
    { MD_STATS, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList, kAudioServerPlugInCustomPropertyDataTypeNone }
};

__attribute__((visibility("default")))
void *MicDeskFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    ++refs;
    return &interface;
}

static ULONG retain(void *self) { return ++refs; }
static ULONG release(void *self) { return --refs; }
static HRESULT query(void *self, REFIID identifier, LPVOID *out) {
    if (!out) return E_POINTER;
    *out = NULL;
    CFUUIDRef uuid = CFUUIDCreateFromUUIDBytes(NULL, identifier);
    bool ok = CFEqual(uuid, IUnknownUUID) || CFEqual(uuid, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(uuid);
    if (!ok) return E_NOINTERFACE;
    retain(self);
    *out = &interface;
    return S_OK;
}

static OSStatus initialize(Driver driver, AudioServerPlugInHostRef inHost) {
    if (driver != &interface || !inHost) return kAudioHardwareBadObjectError;
    host = inHost;
    if (!pipeState) pipeState = MDPipeCreate();
    if (!pipeState) return kAudioHardwareUnspecifiedError;
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    ticksPerFrame = (1e9 * info.denom / info.numer) / MD_SAMPLE_RATE;
    reclaimAfter = 3000000000ull * info.denom / info.numer;
    epoch = mach_absolute_time();
    seed = 1;
    return noErr;
}

static OSStatus create(Driver d, CFDictionaryRef description, const Client *c, AudioObjectID *out) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus destroy(Driver d, AudioObjectID device) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus client(Driver d, AudioObjectID device, const Client *c) {
    return device == Device ? noErr : kAudioHardwareBadDeviceError;
}
static OSStatus configuration(Driver d, AudioObjectID device, UInt64 action, void *info) {
    return kAudioHardwareUnsupportedOperationError;
}

// Centralize existence, size and get so the three HAL queries cannot disagree.
typedef struct { UInt32 size; void *bytes; UInt32 *actual; } Result;
static OSStatus sendValue(Result r, const void *bytes, UInt32 size) {
    if (!r.bytes) { *r.actual = size; return noErr; }
    *r.actual = 0;
    if (size > r.size) return kAudioHardwareBadPropertySizeError;
    if (size) memcpy(r.bytes, bytes, size);
    *r.actual = size;
    return noErr;
}
static OSStatus number(Result r, UInt32 n) { return sendValue(r, &n, sizeof(n)); }
static OSStatus object(Result r, CFTypeRef value) {
    OSStatus s = sendValue(r, &value, sizeof(value));
    if (r.bytes && !s) CFRetain(value);
    return s;
}
static OSStatus empty(Result r) { return sendValue(r, NULL, 0); }

static OSStatus property(AudioObjectID id, const Address *a, UInt32 qSize, const void *qualifier, Result r) {
    if (id < Plugin || id > Stream) return kAudioHardwareBadObjectError;
    if (!a || a->mElement != kAudioObjectPropertyElementMain) return kAudioHardwareUnknownPropertyError;
    bool global = a->mScope == kAudioObjectPropertyScopeGlobal;
    bool input = a->mScope == kAudioObjectPropertyScopeInput;
    bool output = a->mScope == kAudioObjectPropertyScopeOutput;
    if (!global && !(id == Device && (input || output))) return kAudioHardwareUnknownPropertyError;
    AudioObjectPropertySelector key = a->mSelector;
    if (key == kAudioObjectPropertyOwnedObjects) {
        if (id == Stream || output) return empty(r);
        if (qSize) {
            if (!qualifier || qSize % sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
            bool match = false;
            AudioClassID child = id == Plugin ? kAudioDeviceClassID : kAudioStreamClassID;
            for (UInt32 i = 0; i < qSize / sizeof(AudioClassID); ++i) {
                AudioClassID filter = ((const AudioClassID *)qualifier)[i];
                if (filter == kAudioObjectClassID || filter == child) match = true;
            }
            if (!match) return empty(r);
        }
        return number(r, id == Plugin ? Device : Stream);
    }
    if (global) switch (key) {
        case kAudioObjectPropertyBaseClass: return number(r, kAudioObjectClassID);
        case kAudioObjectPropertyClass:
            return number(r, id == Plugin ? kAudioPlugInClassID : id == Device ? kAudioDeviceClassID : kAudioStreamClassID);
        case kAudioObjectPropertyOwner: return number(r, id == Plugin ? kAudioObjectUnknown : id == Device ? Plugin : Device);
        case kAudioObjectPropertyName: return object(r, id == Stream ? CFSTR("Mono") : CFSTR("MicDock"));
        case kAudioObjectPropertyManufacturer: return object(r, CFSTR("MicDock"));
        case kAudioObjectPropertyCustomPropertyInfoList:
            return id == Device ? sendValue(r, properties, sizeof(properties)) : empty(r);
    }
    if (id == Plugin) switch (key) {
        case kAudioPlugInPropertyBundleID: return object(r, CFSTR("local.micdesk.input.driver"));
        case kAudioPlugInPropertyResourceBundle: return object(r, CFSTR(""));
        case kAudioPlugInPropertyDeviceList: return number(r, Device);
        case kAudioPlugInPropertyBoxList:
        case kAudioPlugInPropertyClockDeviceList: return empty(r);
        case kAudioPlugInPropertyTranslateUIDToBox:
        case kAudioPlugInPropertyTranslateUIDToClockDevice: return number(r, kAudioObjectUnknown);
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            if (!r.bytes) return number(r, 0);
            if (!qualifier || qSize != sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
            CFStringRef uid = *(CFStringRef const *)qualifier;
            return number(r, uid && CFEqual(uid, CFSTR(MD_DEVICE_UID)) ? Device : kAudioObjectUnknown);
        }
    }
    if (id == Device) {
        switch (key) {
            case kAudioDevicePropertyStreams: return output ? empty(r) : number(r, Stream);
            case kAudioObjectPropertyControlList: return empty(r);
            case kAudioDevicePropertyDeviceCanBeDefaultDevice: return number(r, input);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset: return number(r, 0);
        }
        if (global) switch (key) {
            case kAudioDevicePropertyDeviceUID: return object(r, CFSTR(MD_DEVICE_UID));
            case kAudioDevicePropertyModelUID: return object(r, CFSTR("local.micdesk.model.48k"));
            case kAudioDevicePropertyTransportType: return number(r, kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices: return number(r, Device);
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyIsHidden: return number(r, 0);
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable: return number(r, 1);
            case kAudioDevicePropertyClockAlgorithm: return number(r, kAudioDeviceClockAlgorithmRaw);
            case kAudioDevicePropertyDeviceIsRunning: return number(r, clients != 0);
            case kAudioDevicePropertyNominalSampleRate:
                return sendValue(r, &mono.mSampleRate, sizeof(Float64));
            case kAudioDevicePropertyAvailableNominalSampleRates: {
                AudioValueRange rates = {MD_SAMPLE_RATE, MD_SAMPLE_RATE};
                return sendValue(r, &rates, sizeof(rates));
            }
            case kAudioDevicePropertyZeroTimeStampPeriod: return number(r, Period);
            case MD_STATS: {
                if (!r.bytes) { *r.actual = sizeof(CFDataRef); return noErr; }
                MDPipeStats stats = MDPipeInspect(pipeState);
                CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&stats, sizeof(stats));
                if (!data) return kAudioHardwareUnspecifiedError;
                OSStatus result = object(r, data);
                CFRelease(data);
                return result;
            }
            case MD_SELECTOR: return object(r, clients && active ? kCFBooleanTrue : kCFBooleanFalse);
        }
    }
    if (id == Stream) switch (key) {
        case kAudioStreamPropertyIsActive: return number(r, active);
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyStartingChannel: return number(r, 1);
        case kAudioStreamPropertyLatency: return number(r, 0);
        case kAudioStreamPropertyTerminalType: return number(r, kAudioStreamTerminalTypeMicrophone);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: return sendValue(r, &mono, sizeof(mono));
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            AudioStreamRangedDescription available = {mono, {MD_SAMPLE_RATE, MD_SAMPLE_RATE}};
            return sendValue(r, &available, sizeof(available));
        }
    }
    return kAudioHardwareUnknownPropertyError;
}

static Boolean has(Driver d, AudioObjectID id, pid_t pid, const Address *a) {
    UInt32 ignored;
    return !property(id, a, 0, NULL, (Result){0, NULL, &ignored});
}
static OSStatus settable(Driver d, AudioObjectID id, pid_t pid, const Address *a, Boolean *out) {
    if (!has(d, id, pid, a)) return kAudioHardwareUnknownPropertyError;
    *out = (id == Device && a->mSelector == MD_SELECTOR)
        || (id == Stream && a->mSelector == kAudioStreamPropertyIsActive);
    return noErr;
}
static OSStatus size(Driver d, AudioObjectID id, pid_t pid, const Address *a,
                     UInt32 qSize, const void *qualifier, UInt32 *out) {
    return property(id, a, qSize, qualifier, (Result){0, NULL, out});
}
static OSStatus get(Driver d, AudioObjectID id, pid_t pid, const Address *a,
                    UInt32 qSize, const void *qualifier, UInt32 capacity, UInt32 *used, void *out) {
    return property(id, a, qSize, qualifier, (Result){capacity, out, used});
}

// All writer and client lifecycle transitions share this non-realtime lock.
// A generation and the caller PID distinguish delayed packets from a new feed.
static void resetPipe(void) {
    MDPipeEnd(pipeState, generation);
    if (writer && clients && active) generation = MDPipeBegin(pipeState);
}
static OSStatus acceptPacket(pid_t pid, CFDataRef data) {
    if (!data || CFGetTypeID(data) != CFDataGetTypeID() ||
        CFDataGetLength(data) < (CFIndex)sizeof(MDHeader)) return kAudioHardwareBadPropertySizeError;
    MDHeader h;
    CFDataGetBytes(data, CFRangeMake(0, sizeof(h)), (UInt8 *)&h);
    if (!h.session || h.count > MD_CAPACITY || (h.command == MD_AUDIO) != (h.count > 0)
        || CFDataGetLength(data) != (CFIndex)(sizeof(h) + h.count * sizeof(float)))
        return kAudioHardwareBadPropertySizeError;
    uint64_t now = mach_continuous_time();
    if (h.command == MD_BEGIN) {
        if (writer && now - lastMessage < reclaimAfter) return kAudioHardwareIllegalOperationError;
        writer = h.session;
        owner = pid;
        resetPipe();
    } else {
        if (owner != pid || writer != h.session) return kAudioHardwareIllegalOperationError;
        if (h.command == MD_AUDIO) {
            if (clients && active) {
                float samples[MD_CAPACITY];
                CFDataGetBytes(data, CFRangeMake(sizeof(h), h.count * sizeof(float)), (UInt8 *)samples);
                if (!MDPipeWrite(pipeState, generation, samples, h.count)) return kAudioHardwareIllegalOperationError;
            }
        } else if (h.command == MD_END) {
            writer = 0;
            owner = 0;
            resetPipe();
        } else if (h.command != MD_KEEPALIVE) return kAudioHardwareIllegalOperationError;
    }
    lastMessage = now;
    return noErr;
}

static OSStatus set(Driver d, AudioObjectID id, pid_t pid, const Address *a,
                    UInt32 qSize, const void *qualifier, UInt32 length, const void *value) {
    Boolean writable = false;
    OSStatus status = settable(d, id, pid, a, &writable);
    if (status) return status;
    if (!writable) return kAudioHardwareIllegalOperationError;
    if (!value || qSize) return kAudioHardwareBadPropertySizeError;
    if (id == Device) {
        if (length != sizeof(CFDataRef)) return kAudioHardwareBadPropertySizeError;
        os_unfair_lock_lock(&lifecycle);
        status = acceptPacket(pid, *(CFDataRef const *)value);
        os_unfair_lock_unlock(&lifecycle);
        return status;
    }
    if (length != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    bool enabled = *(const UInt32 *)value != 0;
    os_unfair_lock_lock(&lifecycle);
    bool changed = active != enabled;
    if (changed) { active = enabled; resetPipe(); }
    os_unfair_lock_unlock(&lifecycle);
    if (changed && host->PropertiesChanged) host->PropertiesChanged(host, Stream, 1, a);
    return noErr;
}

static OSStatus start(Driver d, AudioObjectID id, UInt32 clientID) {
    if (id != Device) return kAudioHardwareBadDeviceError;
    os_unfair_lock_lock(&lifecycle);
    if (++clients == 1) {
        epoch = mach_absolute_time();
        ++seed;
        resetPipe();
    }
    os_unfair_lock_unlock(&lifecycle);
    return noErr;
}

static OSStatus stop(Driver d, AudioObjectID id, UInt32 clientID) {
    if (id != Device) return kAudioHardwareBadDeviceError;
    os_unfair_lock_lock(&lifecycle);
    bool running = clients > 0;
    if (running && --clients == 0) resetPipe();
    os_unfair_lock_unlock(&lifecycle);
    return running ? noErr : kAudioHardwareNotRunningError;
}

static OSStatus stamp(Driver d, AudioObjectID id, UInt32 clientID, Float64 *sample,
                      UInt64 *time, UInt64 *outSeed) CA_REALTIME_API {
    if (id != Device) return kAudioHardwareBadDeviceError;
    UInt64 anchor = epoch;
    UInt64 cycles = (UInt64)((double)(mach_absolute_time() - anchor) / (ticksPerFrame * Period));
    *sample = (double)cycles * Period;
    *time = anchor + (UInt64)(*sample * ticksPerFrame);
    *outSeed = seed;
    return noErr;
}

static OSStatus will(Driver d, AudioObjectID id, UInt32 clientID, UInt32 op, Boolean *doIt, Boolean *inPlace) {
    if (id != Device) return kAudioHardwareBadDeviceError;
    *doIt = op == kAudioServerPlugInIOOperationReadInput;
    *inPlace = true;
    return noErr;
}
static OSStatus boundary(Driver d, AudioObjectID id, UInt32 clientID, UInt32 op, UInt32 frames,
                         const Cycle *cycle) CA_REALTIME_API {
    return id == Device ? noErr : kAudioHardwareBadDeviceError;
}
static OSStatus process(Driver d, AudioObjectID id, AudioObjectID stream, UInt32 clientID, UInt32 op,
                        UInt32 frames, const Cycle *cycle, void *main, void *secondary) CA_REALTIME_API {
    if (id != Device || stream != Stream) return kAudioHardwareBadObjectError;
    if (op != kAudioServerPlugInIOOperationReadInput) return kAudioHardwareUnsupportedOperationError;
    if (!main) return kAudioHardwareIllegalOperationError;
    if (clients && active) MDPipeRead(pipeState, main, frames);
    else memset(main, 0, frames * sizeof(float));
    return noErr;
}

static AudioServerPlugInDriverInterface methods = {
    .QueryInterface = query, .AddRef = retain, .Release = release, .Initialize = initialize,
    .CreateDevice = create, .DestroyDevice = destroy, .AddDeviceClient = client, .RemoveDeviceClient = client,
    .PerformDeviceConfigurationChange = configuration, .AbortDeviceConfigurationChange = configuration,
    .HasProperty = has, .IsPropertySettable = settable, .GetPropertyDataSize = size,
    .GetPropertyData = get, .SetPropertyData = set,
    .StartIO = start, .StopIO = stop, .GetZeroTimeStamp = stamp, .WillDoIOOperation = will,
    .BeginIOOperation = boundary, .DoIOOperation = process, .EndIOOperation = boundary
};
