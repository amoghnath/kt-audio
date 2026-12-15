// Input: mono 16 kHz float32 PCM. Output: start/end in centiseconds and text.
#include "whisper.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <vector>

constexpr int rate = WHISPER_SAMPLE_RATE;
constexpr int cs = rate / 100;
struct Span { int start, end; };

static void log_error(ggml_log_level level, const char *text, void *) {
    if (level == GGML_LOG_LEVEL_ERROR || getenv("KT_DEBUG")) fputs(text, stderr);
}

// Dragonfly has no timestamp tokens. Split on detected pauses and keep windows
// short enough for Telugu's relatively high number of tokens per second.
static std::vector<Span> passages(whisper_vad_context *vad, float *audio, int count) {
    auto p = whisper_vad_default_params();
    p.threshold = 0.4f;
    p.min_silence_duration_ms = 360;
    p.min_speech_duration_ms = 180;
    p.speech_pad_ms = 200;
    p.max_speech_duration_s = 13;
    auto *segments = whisper_vad_segments_from_samples(vad, p, audio, count);
    if (!segments) throw std::runtime_error("Speech detection failed");
    std::vector<Span> result;
    for (int i = 0; i < whisper_vad_segments_n_segments(segments); ++i) {
        int start = int(whisper_vad_segments_get_segment_t0(segments, i)) * cs;
        int end = std::min(count, int(whisper_vad_segments_get_segment_t1(segments, i)) * cs);
        if (!result.empty() && start - result.back().end < 150 * cs &&
            end - result.back().start <= 13 * rate) {
            result.back().end = end;
            continue;
        }
        // Silero can merge runs of continuous speech. Find a quiet cut in
        // the last few seconds so a single utterance cannot overflow the decoder.
        while (end - start > 14 * rate) {
            int cut = start + 12 * rate;
            float quietest = 1e9;
            for (int j = start + 10 * rate; j < start + 13 * rate; j += cs) {
                float energy = 0;
                for (int k = j - 3 * cs; k < j + 3 * cs; ++k) energy += audio[k] * audio[k];
                if (energy < quietest) { quietest = energy; cut = j; }
            }
            result.push_back({start, cut});
            start = cut;
        }
        if (end > start) result.push_back({start, end});
    }
    whisper_vad_free_segments(segments);
    return result;
}

int main(int argc, char **argv) try {
    if (argc != 5) return 2;
    whisper_log_set(log_error, nullptr);
    auto cp = whisper_context_default_params();
    cp.use_gpu = !getenv("KT_CPU");
    std::unique_ptr<whisper_context, decltype(&whisper_free)> model(
        whisper_init_from_file_with_params(argv[1], cp), whisper_free);
    std::unique_ptr<whisper_vad_context, decltype(&whisper_vad_free)> vad(
        whisper_vad_init_from_file_with_params(argv[2], whisper_vad_default_context_params()), whisper_vad_free);
    if (!model || !vad) throw std::runtime_error("Unable to open local speech models");
    auto p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.language = argv[3];
    p.initial_prompt = *argv[4] ? argv[4] : nullptr;
    p.greedy.best_of = 1;
    p.temperature_inc = 0;
    p.no_context = p.no_timestamps = p.single_segment = true;
    p.print_progress = p.print_realtime = p.print_timestamps = false;

    // Keep a small lookahead so minute boundaries do not slice through words.
    constexpr int step = 90 * rate;
    std::vector<float> audio(step + 16 * rate);
    int kept = 0;
    int64_t offset = 0;
    for (;;) {
        int n = kept + int(fread(audio.data() + kept, sizeof(float), audio.size() - kept, stdin));
        if (ferror(stdin)) throw std::runtime_error("Cannot read decoded audio");
        if (!n) break;
        bool last = n < int(audio.size());
        int consumed = last ? n : step;
        for (auto [a, b] : passages(vad.get(), audio.data(), n)) {
            if (!last && a >= step) break;
            consumed = std::max(consumed, b);
            if (whisper_full(model.get(), p, audio.data() + a, b - a) != 0)
                throw std::runtime_error("Speech decoding failed");
            std::string text;
            for (int i = 0; i < whisper_full_n_segments(model.get()); ++i)
                text += whisper_full_get_segment_text(model.get(), i);
            for (char &c : text) if (c == '\n' || c == '\t' || c == '\r') c = ' ';
            printf("%lld\t%lld\t%s\n", (offset + a) / cs, (offset + b) / cs, text.c_str());
            fflush(stdout);
        }
        if (last) break;
        offset += consumed;
        kept = n - consumed;
        std::copy(audio.begin() + consumed, audio.end(), audio.begin());
    }
    return 0;
} catch (const std::exception &e) {
    fprintf(stderr, "%s\n", e.what());
    return 1;
}
