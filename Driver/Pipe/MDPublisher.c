#include "MDWire.h"
#include <CoreAudio/AudioHardware.h>

static const AudioObjectPropertyAddress feed = {
    MD_SELECTOR, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
};

uint32_t MDLocateInput(void) {
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 length = sizeof(device);
    CFStringRef uid = CFSTR(MD_DEVICE_UID);
    OSStatus status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof(uid), &uid, &length, &device);
    Boolean writable = false;
    if (status || !device || length != sizeof(device) ||
        AudioObjectIsPropertySettable(device, &feed, &writable) || !writable) return 0;
    return device;
}

bool MDInputHasClients(uint32_t device) {
    // The calling app need not itself be a recording client.
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    UInt32 value = 0, length = sizeof(value);
    return device && !AudioObjectGetPropertyData(device, &address, 0, NULL, &length, &value)
        && length == sizeof(value) && value != 0;
}

static bool sendPacket(uint32_t device, uint32_t command, uint64_t session, const float *pcm, size_t n) {
    CFDataRef message = MDMessage(command, session, pcm, n);
    if (!message) return false;
    OSStatus result = AudioObjectSetPropertyData(device, &feed, 0, NULL, sizeof(message), &message);
    CFRelease(message);
    return result == noErr;
}

bool MDInputBegin(uint32_t device, uint64_t session) {
    return sendPacket(device, MD_BEGIN, session, NULL, 0);
}
bool MDInputSend(uint32_t device, uint64_t session, const float *pcm, size_t n) {
    return n && sendPacket(device, MD_AUDIO, session, pcm, n);
}
bool MDInputEnd(uint32_t device, uint64_t session) {
    return sendPacket(device, MD_END, session, NULL, 0);
}

bool MDInputInspect(uint32_t device, MDPipeStats *stats) {
    AudioObjectPropertyAddress address = { MD_STATS, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CFDataRef data = NULL;
    UInt32 size = sizeof(data);
    if (!device || !stats || AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &data) || !data)
        return false;
    bool valid = size == sizeof(data) && CFGetTypeID(data) == CFDataGetTypeID()
        && CFDataGetLength(data) == sizeof(*stats);
    if (valid) CFDataGetBytes(data, CFRangeMake(0, sizeof(*stats)), (UInt8 *)stats);
    CFRelease(data);
    return valid;
}

bool MDInputKeepAlive(uint32_t device, uint64_t session) {
    return sendPacket(device, MD_KEEPALIVE, session, NULL, 0);
}
