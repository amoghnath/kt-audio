// Feed generated samples through the real capture callback without opening a device.
#define main kt_capture_main
#include "../capture.mm"
#undef main

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 4) return 2;
        Session session;
        std::string source(argv[1]);
        session.mic = source != "system";
        session.system = source != "mic";
        session.systemChannels = session.system ? 2 : 0;
        session.openFile(argv[2], 16000);
        float mic[512], stereo[1024];
        struct Input { UInt32 count; AudioBuffer buffers[2]; } input{};
        while (auto n = fread(mic, sizeof(float), 512, stdin)) {
            for (size_t i = 0; i < n; ++i) stereo[2*i] = stereo[2*i+1] = mic[i] * 0.5f;
            input.count = 0;
            if (session.mic) input.buffers[input.count++] = {1, UInt32(n * 4), mic};
            if (session.system) input.buffers[input.count++] = {2, UInt32(n * 8), stereo};
            receive(0, nullptr, reinterpret_cast<AudioBufferList *>(&input), nullptr, nullptr, nullptr, &session);
        }
        session.finish();
    }
}
