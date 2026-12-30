#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#include <stdatomic.h>
#include <math.h>
#include <unistd.h>
#include <mach/mach_time.h>
#include "MDPipe.h"

static atomic_uint frames, signalFrames, peak, blocks, discontinuities;
static _Atomic uint64_t firstCallback, firstSignal, lastCallback;
static atomic_uint firstBuffer;
static double expectedSample;
static bool hasSampleTime;
static OSStatus measure(AudioObjectID device, const AudioTimeStamp *now,
    const AudioBufferList *in, const AudioTimeStamp *when, AudioBufferList *out,
    const AudioTimeStamp *outputTime, void *ctx) {
    if (!in || in->mNumberBuffers != 1 || !in->mBuffers[0].mData) return noErr;
    const float *x = in->mBuffers[0].mData;
    unsigned n = in->mBuffers[0].mDataByteSize / sizeof(float), count=0;
    float max=0;
    for(unsigned i=0;i<n;i++) {
        float v=fabsf(x[i]);
        if(v>0 && v<=1) {count++; if(v>max) max=v;}
    }
    uint64_t ticks = mach_continuous_time();
    if (!atomic_load(&firstCallback)) {
        atomic_store(&firstCallback, ticks);
        atomic_store(&firstBuffer, n);
    }
    if (count && !atomic_load(&firstSignal)) atomic_store(&firstSignal, ticks);
    atomic_store(&lastCallback, ticks);
    if (when && (when->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (hasSampleTime && fabs(when->mSampleTime - expectedSample) > 0.5)
            atomic_fetch_add(&discontinuities, 1);
        expectedSample = when->mSampleTime + n;
        hasSampleTime = true;
    } else hasSampleTime = false;
    atomic_fetch_add(&blocks,1);
    atomic_fetch_add(&frames,n);
    atomic_fetch_add(&signalFrames,count);
    unsigned value=(unsigned)(max*10000000);
    if (value>atomic_load(&peak)) atomic_store(&peak,value);
    return noErr;
}
#define CHECK(expr) do { OSStatus e=(expr); if(e){printf("line=%d error=%d\n",__LINE__,(int)e);return 1;} }while(0)
int main(int argc, char **argv) { @autoreleasepool {
    int seconds = argc == 2 ? atoi(argv[1]) : 18;
    if (seconds < 1 || seconds > 1800) return 5;
    mach_timebase_info_data_t scale;
    mach_timebase_info(&scale);
    double toMS = scale.numer / (1e6 * scale.denom);
    setbuf(stdout,NULL);
    CFStringRef uid=CFSTR("local.micdesk.input.mono");
    AudioObjectPropertyAddress a={kAudioHardwarePropertyTranslateUIDToDevice,kAudioObjectPropertyScopeGlobal,0};
    AudioDeviceID device=0;
    UInt32 size=sizeof(device);
    CHECK(AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,sizeof(uid),&uid,&size,&device));
    if (!device) return 2;
    a.mSelector=kAudioDevicePropertyStreamFormat;
    a.mScope=kAudioDevicePropertyScopeInput;
    AudioStreamBasicDescription format={0};size=sizeof(format);
    CHECK(AudioObjectGetPropertyData(device,&a,0,NULL,&size,&format));
    printf("MicDesk rate=%.0f channels=%u\n",format.mSampleRate,format.mChannelsPerFrame);
    if(format.mSampleRate!=48000 || format.mChannelsPerFrame!=1 || !(format.mFormatFlags & kAudioFormatFlagIsFloat) || format.mBytesPerFrame!=4) return 3;
    dispatch_semaphore_t auth=dispatch_semaphore_create(0);
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL allowed) { dispatch_semaphore_signal(auth); }];
    if (dispatch_semaphore_wait(auth,dispatch_time(DISPATCH_TIME_NOW,60*NSEC_PER_SEC)) ||
        [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]!=AVAuthorizationStatusAuthorized) {
        puts("Permission unavailable");return 4;
    }
    AudioDeviceIOProcID proc=NULL;
    CHECK(AudioDeviceCreateIOProcID(device,measure,NULL,&proc));
    uint64_t start = mach_continuous_time();
    CHECK(AudioDeviceStart(device,proc));
    puts("Reading only MicDesk");
    bool diagnostics = false;
    uint64_t total = 0;
    for(int t=1;t<=seconds;t++) {
        sleep(1);
        unsigned p=atomic_exchange(&peak,0);
        unsigned n = atomic_exchange(&frames,0);
        total += n;
        printf("%02d blocks=%u frames=%u nonzero=%u peak=%.1f dBFS callbackGaps=%u lastTick=%llu\n",
            t,atomic_exchange(&blocks,0),n,atomic_exchange(&signalFrames,0),
            p?20*log10(p/10000000.0):-150,atomic_load(&discontinuities),atomic_load(&lastCallback));
        MDPipeStats s;
        if (t == 1 || diagnostics) {
            diagnostics = MDInputInspect(device, &s);
            if (!diagnostics) puts("Driver queue diagnostics unavailable. Zero samples alone do not imply lost audio.");
            else printf("generation=%llu received=%llu delivered=%llu queued=%llu padded=%llu busy=%llu dropped=%llu expired=%llu queueAgeMs(p50,p95,max)=%llu,%llu,%llu writeTick=%llu readTick=%llu\n",
                s.generation,s.received,s.delivered,s.queued,s.silent,s.busy,s.dropped,s.expired,
                s.ageMedianMs,s.ageP95Ms,s.oldestMs,s.lastWrite,s.lastRead);
        }
    }
    CHECK(AudioDeviceStop(device,proc));
    CHECK(AudioDeviceDestroyIOProcID(device,proc));
    total += atomic_exchange(&frames,0);
    uint64_t first = atomic_load(&firstCallback), signal = atomic_load(&firstSignal);
    printf("totalFrames=%llu firstCallbackMs=%.2f firstNonzeroMs=%.2f nsPerTick=%.6f\n",
        total, first ? (first-start)*toMS : -1, signal ? (signal-start)*toMS : -1, toMS*1e6);
    if (first && total > atomic_load(&firstBuffer)) {
        // Elapsed callback time compared with delivered sample duration. This
        // includes scheduler jitter, not solely microphone oscillator drift.
        double elapsed = (atomic_load(&lastCallback) - first) * toMS;
        double pcm = (total - atomic_load(&firstBuffer)) * 1000.0 / MD_SAMPLE_RATE;
        printf("callbackSpanMs=%.2f pcmSpanMs=%.2f spanDifferenceMs=%.2f\n", elapsed, pcm, elapsed-pcm);
    }
    puts("Closed");
    return 0;
}}
