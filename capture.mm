// Core Audio's private aggregate gives the mic and system tap a single clock.
// Keep disk I/O and memory allocation off the real-time audio thread.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <csignal>
#include <poll.h>
#include <stdexcept>
#include <string>
#include <unistd.h>

static volatile sig_atomic_t stopping = 0;
static void stop(int) { stopping = 1; }
static void check(OSStatus status, const char *operation) {
    if (status) throw std::runtime_error(std::string(operation) + " (Core Audio " + std::to_string(status) + ")");
}

template<class T> static T get(AudioObjectID id, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress address{selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    T value{};
    UInt32 size = sizeof(value);
    check(AudioObjectGetPropertyData(id, &address, 0, nullptr, &size, &value), "Cannot read audio device");
    return value;
}

static AudioDeviceID defaultInput() {
    auto device = get<AudioDeviceID>(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultInputDevice);
    if (!device) throw std::runtime_error("No default microphone. Check System Settings > Sound > Input.");
    return device;
}

static void requestMic() {
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusNotDetermined) {
        auto ready = dispatch_semaphore_create(0);
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL) {
            dispatch_semaphore_signal(ready);
        }];
        while (!stopping && dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5))) {}
    }
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized)
        throw std::runtime_error("Allow Microphone access for your terminal or KT Audio in System Settings > Privacy & Security.");
}

struct Session {
    AudioObjectID tap = 0, aggregate = 0, device = 0;
    AudioDeviceIOProcID proc = nullptr;
    ExtAudioFileRef file = nullptr;
    bool mic = false, system = false, running = false;
    UInt32 systemChannels = 0;
    std::atomic<int> peaks[2]{};
    std::atomic<uint64_t> frames{0};
    std::atomic<OSStatus> error{0};
    static constexpr unsigned capacity = 16384;
    int16_t pcm[2 * capacity];

    ~Session() {
        if (running) AudioDeviceStop(device, proc);
        if (proc) AudioDeviceDestroyIOProcID(device, proc);
        if (aggregate) AudioHardwareDestroyAggregateDevice(aggregate);
        if (tap) AudioHardwareDestroyProcessTap(tap);
        if (file) ExtAudioFileDispose(file);
    }

    void setup() {
        if (mic) {
            requestMic();
            device = defaultInput();
            NSString *name = CFBridgingRelease(get<CFStringRef>(device, kAudioObjectPropertyName));
            fprintf(stderr, "Microphone  %s\n", name.UTF8String);
        }
        if (!system) return;
        CATapDescription *desc = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[]];
        desc.name = @"KT Audio";
        desc.privateTap = YES;
        desc.muteBehavior = CATapUnmuted;
        check(AudioHardwareCreateProcessTap(desc, &tap), "Cannot capture Mac audio. Check Screen & System Audio Recording permission");
        auto fmt = get<AudioStreamBasicDescription>(tap, kAudioTapPropertyFormat);
        systemChannels = fmt.mChannelsPerFrame;
        if (!systemChannels) throw std::runtime_error("No system audio channels available");
        NSMutableDictionary *config = [@{
            @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
            @kAudioAggregateDeviceNameKey: @"KT Audio",
            @kAudioAggregateDeviceIsPrivateKey: @YES,
            @kAudioAggregateDeviceIsStackedKey: @NO,
            @kAudioAggregateDeviceTapAutoStartKey: @NO,
            @kAudioAggregateDeviceTapListKey: @[@{
                @kAudioSubTapUIDKey: desc.UUID.UUIDString,
                @kAudioSubTapDriftCompensationKey: @YES
            }]
        } mutableCopy];
        if (mic) {
            NSString *uid = CFBridgingRelease(get<CFStringRef>(device, kAudioDevicePropertyDeviceUID));
            config[@kAudioAggregateDeviceMainSubDeviceKey] = uid;
            config[@kAudioAggregateDeviceSubDeviceListKey] = @[@{@kAudioSubDeviceUIDKey: uid}];
        }
        check(AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config, &aggregate), "Cannot connect Mac audio");
        device = aggregate;
    }

    void openFile(const char *path, double rate) {
        UInt32 channels = mic + system;
        AudioStreamBasicDescription fmt{rate, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                        2 * channels, 1, 2 * channels, channels, 16, 0};
        NSURL *url = [NSURL fileURLWithPath:@(path)];
        check(ExtAudioFileCreateWithURL((__bridge CFURLRef)url, kAudioFileCAFType, &fmt, nullptr, 0, &file),
              "Cannot create audio file");
        check(ExtAudioFileWriteAsync(file, 0, nullptr), "Cannot prepare audio writer");
    }

    void append(const AudioBufferList *input) {
        if (!input || !input->mNumberBuffers || error.load()) return;
        UInt32 total = 0, n = 0;
        for (UInt32 i = 0; i < input->mNumberBuffers; ++i) {
            const auto &buf = input->mBuffers[i];
            total += buf.mNumberChannels;
            if (!buf.mNumberChannels || !buf.mData) continue;
            auto size = buf.mDataByteSize / (sizeof(float) * buf.mNumberChannels);
            if (n && size != n) { error = kAudioHardwareBadPropertySizeError; return; }
            n = size;
        }
        if (!n) return;
        if (n > capacity || total < systemChannels || (mic && total == systemChannels)) {
            error = kAudioHardwareUnsupportedOperationError;
            return;
        }
        // The tap follows the hardware input streams. Handle planar and
        // interleaved devices. Each source retains its own channel until mixing.
        UInt32 micChannels = mic ? total - systemChannels : 0;
        UInt32 channels = mic + system;
        int high[2]{};
        for (UInt32 f = 0; f < n; ++f) {
            float level[2]{};
            UInt32 c = 0;
            for (UInt32 i = 0; i < input->mNumberBuffers; ++i) {
                const auto &buf = input->mBuffers[i];
                const float *samples = static_cast<const float *>(buf.mData);
                for (UInt32 j = 0; j < buf.mNumberChannels; ++j, ++c)
                    if (samples) level[c >= micChannels] += samples[f * buf.mNumberChannels + j];
            }
            for (int k = 0; k < 2; ++k) {
                if (!(k ? system : mic)) continue;
                float sample = level[k] / (k ? systemChannels : micChannels);
                int value = int(std::clamp(sample, -1.f, 1.f) * 32767);
                high[k] = std::max(high[k], std::abs(value));
                pcm[f * channels + (k && mic)] = value;
            }
        }
        AudioBufferList data{1, {{channels, 2 * channels * n, pcm}}};
        if (file) error = ExtAudioFileWriteAsync(file, n, &data);
        frames += n;
        for (int k = 0; k < 2; ++k) if (high[k] > peaks[k]) peaks[k] = high[k];
    }

    void finish() {
        if (running) {
            check(AudioDeviceStop(device, proc), "Cannot stop audio");
            running = false;
        }
        if (file) {
            auto status = ExtAudioFileDispose(file);
            file = nullptr;
            check(status, "Cannot finish audio file");
        }
        check(error, "Recording interrupted. Check input devices and free disk space");
        if (!frames) throw std::runtime_error("No samples received. Check your audio permissions.");
    }
};

static OSStatus receive(AudioDeviceID, const AudioTimeStamp *, const AudioBufferList *input,
                        const AudioTimeStamp *, AudioBufferList *, const AudioTimeStamp *, void *context) {
    static_cast<Session *>(context)->append(input);
    return noErr;
}

static void record(Session &s, const char *path, double seconds) {
    s.setup();
    double rate = get<Float64>(s.device, kAudioDevicePropertyNominalSampleRate);
    if (rate < 8000) throw std::runtime_error("The audio device has no valid sample rate");
    const bool checking = !strcmp(path, "--check");
    if (!checking) s.openFile(path, rate);
    check(AudioDeviceCreateIOProcID(s.device, receive, &s, &s.proc), "Cannot attach audio inputs");
    check(AudioDeviceStart(s.device, s.proc), "Cannot start recording. Check audio permissions");
    s.running = true;
    bool terminal = isatty(STDIN_FILENO);
    if (checking) fprintf(stderr, "Checking levels for 5 seconds. No audio is saved.\n");
    else fprintf(stderr, "Recording   %s to stop\n", terminal ? "Press Enter or Ctrl+C" : "Press Ctrl+C");
    uint64_t previous = 0;
    int stalled = 0;
    bool heard[2]{};
    while (!stopping && !s.error) {
        pollfd input{STDIN_FILENO, POLLIN, 0};
        bool done = poll(&input, terminal ? 1 : 0, 200) > 0;
        if (done && (input.revents & POLLIN)) { char line[128]; (void)read(0, line, sizeof(line)); }
        auto current = s.frames.load();
        if (current != previous) stalled = 0;
        else if (++stalled > 50) { s.error = kAudioHardwareNotRunningError; break; }
        previous = current;
        int elapsed = int(current / rate);
        if (terminal) fprintf(stderr, "\r%02d:%02d:%02d ", elapsed/3600, elapsed/60%60, elapsed%60);
        for (int k = 0; k < 2; ++k) {
            if (!(k ? s.system : s.mic)) continue;
            int peak = s.peaks[k].exchange(0);
            heard[k] |= peak > 8;
            int bars = int(std::clamp(13 + 4 * std::log10(std::max(1, peak) / 32768.), 0., 12.));
            if (terminal) fprintf(stderr, " %s [%-12.*s]", k ? "Mac" : "Mic", bars, "############");
        }
        if (done || (seconds > 0 && current >= seconds * rate)) break;
    }
    fprintf(stderr, "\n");
    s.finish();
    if (s.mic && !heard[0]) fprintf(stderr, "Warning: microphone was silent. Check Sound > Input and Microphone permission.\n");
    if (s.system && !heard[1]) fprintf(stderr, "Warning: Mac audio was silent. Check Screen & System Audio Recording permission.\n");
    if (checking) {
        if ((s.mic && !heard[0]) || (s.system && !heard[1]))
            throw std::runtime_error("One or more inputs were silent during the check.");
        fprintf(stderr, "Sound detected on all selected inputs.\n");
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            if (argc == 2 && !strcmp(argv[1], "--status")) {
                auto access = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
                printf("Microphone permission  %s\n", access == AVAuthorizationStatusAuthorized ? "granted" :
                       access == AVAuthorizationStatusNotDetermined ? "requested on first recording" : "denied or restricted");
                NSString *name = CFBridgingRelease(get<CFStringRef>(defaultInput(), kAudioObjectPropertyName));
                printf("Default input          %s\n", name.UTF8String);
                return (access == AVAuthorizationStatusDenied || access == AVAuthorizationStatusRestricted) ? 1 : 0;
            }
            if (argc != 4) return 2;
            signal(SIGINT, stop);
            signal(SIGTERM, stop);
            signal(SIGHUP, stop);
            Session s;
            std::string source(argv[1]);
            s.mic = source == "both" || source == "mic";
            s.system = source == "both" || source == "system";
            if (!s.mic && !s.system) return 2;
            record(s, argv[2], atof(argv[3]));
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
