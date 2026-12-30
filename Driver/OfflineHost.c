// Test only. The production publisher is compiled with its three HAL imports
// renamed to these shims. No system audio device is touched, even if present.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreAudio/AudioHardware.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "MDWire.h"

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "FAIL %d: %s\n", __LINE__, #expr); exit(1); } } while (0)
#define GLOBAL(key) ((AudioObjectPropertyAddress){(key), kAudioObjectPropertyScopeGlobal, 0})

static AudioServerPlugInDriverRef driver;
static AudioObjectID device, stream;
static pid_t sender = 101;
static unsigned int notifications;

OSStatus TestGet(AudioObjectID id, const AudioObjectPropertyAddress *a, UInt32 qSize,
                 const void *qualifier, UInt32 *size, void *out) {
    AudioObjectPropertyAddress key = *a;
    if (id == kAudioObjectSystemObject && key.mSelector == kAudioHardwarePropertyTranslateUIDToDevice) {
        id = kAudioObjectPlugInObject;
        key.mSelector = kAudioPlugInPropertyTranslateUIDToDevice;
    }
    if (key.mSelector == kAudioDevicePropertyDeviceIsRunningSomewhere)
        key.mSelector = kAudioDevicePropertyDeviceIsRunning;
    return (*driver)->GetPropertyData(driver, id, sender, &key, qSize, qualifier, *size, size, out);
}

OSStatus TestSet(AudioObjectID id, const AudioObjectPropertyAddress *a, UInt32 qSize,
                 const void *qualifier, UInt32 size, const void *value) {
    return (*driver)->SetPropertyData(driver, id, sender, a, qSize, qualifier, size, value);
}

OSStatus TestWritable(AudioObjectID id, const AudioObjectPropertyAddress *a, Boolean *allowed) {
    return (*driver)->IsPropertySettable(driver, id, sender, a, allowed);
}

static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID id, UInt32 n, const AudioObjectPropertyAddress *a) {
    CHECK(id == stream && n == 1 && a->mSelector == kAudioStreamPropertyIsActive);
    ++notifications;
    return noErr;
}
static AudioServerPlugInHostInterface fakeHost = { .PropertiesChanged = changed };

static void load(const char *path) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), true);
    CHECK(url);
    CFPlugInRef plugin = CFPlugInCreate(NULL, url);
    CHECK(plugin);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugin);
    CHECK(factories && CFArrayGetCount(factories) == 1);
    CFUUIDRef factory = CFArrayGetValueAtIndex(factories, 0);
    AudioServerPlugInDriverRef raw = CFPlugInInstanceCreate(NULL, factory, kAudioServerPlugInTypeUUID);
    CHECK(raw && *raw);
    CHECK((*raw)->QueryInterface(raw, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (void **)&driver) == S_OK);
    (*raw)->Release(raw);
    CHECK((*driver)->Initialize(driver, &fakeHost) == noErr);
    CFRelease(factories);
    CFRelease(url);
    // Keep the bundle loaded until the process exits.
}

static void readFrames(float *buffer, UInt32 count) {
    AudioServerPlugInIOCycleInfo cycle = {0};
    UInt32 op = kAudioServerPlugInIOOperationReadInput;
    memset(buffer, 0xff, count * sizeof(*buffer));
    CHECK(!(*driver)->BeginIOOperation(driver, device, 1, op, count, &cycle));
    CHECK(!(*driver)->DoIOOperation(driver, device, stream, 1, op, count, &cycle, buffer, NULL));
    CHECK(!(*driver)->EndIOOperation(driver, device, 1, op, count, &cycle));
}

static void expectSilence(void) {
    float samples[128];
    readFrames(samples, 128);
    for (unsigned int i = 0; i < 128; i++) CHECK(samples[i] == 0);
}

static void inspect(void) {
    device = MDLocateInput();
    CHECK(device && device != kAudioObjectPlugInObject);
    CFStringRef uid = NULL;
    UInt32 length = sizeof(uid);
    CHECK(!TestGet(device, &GLOBAL(kAudioDevicePropertyDeviceUID), 0, NULL, &length, &uid));
    CHECK(CFEqual(uid, CFSTR(MD_DEVICE_UID)));
    CFRelease(uid);
    CFStringRef name = NULL;
    length = sizeof(name);
    CHECK(!TestGet(device, &GLOBAL(kAudioObjectPropertyName), 0, NULL, &length, &name));
    CHECK(name && CFEqual(name, CFSTR("MicDock")));
    CFRelease(name);
    AudioObjectPropertyAddress streams = GLOBAL(kAudioDevicePropertyStreams);
    streams.mScope = kAudioObjectPropertyScopeOutput;
    CHECK(!(*driver)->GetPropertyDataSize(driver, device, sender, &streams, 0, NULL, &length) && !length);
    streams.mScope = kAudioObjectPropertyScopeInput;
    length = sizeof(stream);
    CHECK(!TestGet(device, &streams, 0, NULL, &length, &stream) && stream);
    AudioStreamBasicDescription format = {0};
    length = sizeof(format) - 1;
    CHECK(TestGet(stream, &GLOBAL(kAudioStreamPropertyVirtualFormat), 0, NULL, &length, &format)
          == kAudioHardwareBadPropertySizeError);
    length = sizeof(format);
    CHECK(!TestGet(stream, &GLOBAL(kAudioStreamPropertyVirtualFormat), 0, NULL, &length, &format));
    CHECK(format.mSampleRate == 48000 && format.mChannelsPerFrame == 1 && format.mBytesPerFrame == 4
          && format.mFormatID == kAudioFormatLinearPCM && (format.mFormatFlags & kAudioFormatFlagIsFloat));
    AudioServerPlugInCustomPropertyInfo property[2];
    length = sizeof(property);
    CHECK(!TestGet(device, &GLOBAL(kAudioObjectPropertyCustomPropertyInfoList), 0, NULL, &length, &property));
    CHECK(property[0].mSelector == MD_SELECTOR && property[0].mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList);
    CHECK(length == sizeof(property) && property[1].mSelector == MD_STATS);
    Boolean writable = true;
    CHECK(!TestWritable(device, &GLOBAL(MD_STATS), &writable) && !writable);
    Boolean yes, inPlace;
    CHECK(!(*driver)->WillDoIOOperation(driver, device, 1, kAudioServerPlugInIOOperationReadInput, &yes, &inPlace));
    CHECK(yes && inPlace);
    CHECK(!(*driver)->WillDoIOOperation(driver, device, 1, kAudioServerPlugInIOOperationWriteMix, &yes, &inPlace));
    CHECK(!yes);
    Float64 sample;
    UInt64 time, seed;
    CHECK(!(*driver)->GetZeroTimeStamp(driver, device, 1, &sample, &time, &seed));
    CHECK(isfinite(sample) && sample >= 0 && time && seed);
    printf("Loaded MicDock driver via CFPlugIn. Stable UID, one 48 kHz Float32 input, no outputs.\n");
}

int main(int argc, const char **argv) {
    CHECK(argc == 2);
    load(argv[1]);
    inspect();
    float source[480], result[512];
    for (int i = 0; i < 480; i++) source[i] = (float)(i - 240) / 240.f;
    CHECK(!MDInputHasClients(device));
    CHECK(MDInputBegin(device, 11));
    CHECK(MDInputSend(device, 11, source, 480));
    CHECK(!(*driver)->StartIO(driver, device, 1));
    CHECK(MDInputHasClients(device));
    expectSilence(); // No pre-roll from before StartIO.
    CHECK(MDInputKeepAlive(device, 11));
    CHECK(!MDInputKeepAlive(device, 12));
    CHECK(!MDInputBegin(device, 12));
    CHECK(!MDInputSend(device, 12, source, 480));
    ++sender;
    CHECK(!MDInputKeepAlive(device, 11));
    CHECK(!MDInputSend(device, 11, source, 480));
    CHECK(!MDInputEnd(device, 11));
    --sender;

    CHECK(MDInputSend(device, 11, source, 480));
    readFrames(result, 128);
    CHECK(!memcmp(source, result, 128 * sizeof(float)));
    readFrames(result, 512);
    CHECK(!memcmp(source + 128, result, 352 * sizeof(float)));
    for (unsigned int i = 352; i < 512; ++i) CHECK(result[i] == 0);

    MDPipeStats stats;
    CHECK(MDInputInspect(device, &stats));
    CHECK(stats.received == 480 && stats.delivered == 480 && stats.queued == 0);
    CHECK(stats.silent == 128 + 160 && !stats.busy && !stats.expired);
    CHECK(stats.ageCount == 2 && stats.firstWrite <= stats.lastRead);
    CHECK(stats.ageMedianMs <= stats.ageP95Ms && stats.ageP95Ms <= stats.oldestMs);
    printf("Readback: 480 unchanged samples including natural zero, %llu inserted zeros.\n", stats.silent);
    CHECK(MDInputSend(device, 11, source, 480));
    CHECK(MDInputEnd(device, 11) && MDInputBegin(device, 12));
    CHECK(!MDInputSend(device, 11, source, 480));
    expectSilence();
    CHECK(!(*driver)->StartIO(driver, device, 2));
    CHECK(!(*driver)->StopIO(driver, device, 1));
    CHECK(MDInputHasClients(device));
    CHECK(MDInputSend(device, 12, source, 480));
    readFrames(result, 1);
    CHECK(result[0] == source[0]);

    UInt32 enabled = 0;
    CHECK(!TestSet(stream, &GLOBAL(kAudioStreamPropertyIsActive), 0, NULL, sizeof(enabled), &enabled));
    CHECK(MDInputSend(device, 12, source, 480));
    enabled = 1;
    CHECK(!TestSet(stream, &GLOBAL(kAudioStreamPropertyIsActive), 0, NULL, sizeof(enabled), &enabled));
    CHECK(notifications == 2);
    expectSilence();

    CFDataRef malformed = CFDataCreate(NULL, (const UInt8 *)"x", 1);
    CHECK(TestSet(device, &GLOBAL(MD_SELECTOR), 0, NULL, sizeof(malformed), &malformed) == kAudioHardwareBadPropertySizeError);
    CFRelease(malformed);
    CHECK(MDInputSend(device, 12, source, 480));
    CHECK(!(*driver)->StopIO(driver, device, 2));
    CHECK(!MDInputHasClients(device));
    CHECK(!(*driver)->StartIO(driver, device, 3));
    expectSilence();
    CHECK(MDInputEnd(device, 12));
    CHECK(!(*driver)->StopIO(driver, device, 3));
    CHECK((*driver)->StopIO(driver, device, 3) == kAudioHardwareNotRunningError);
    (*driver)->Release(driver);
    puts("PASS: publisher ABI, PCM readback, ownership, underflow, switch, mute, malformed data and client lifecycle.");
    return 0;
}
