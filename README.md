# KT Audio

Record knowledge transfer sessions, meetings and demos on Apple silicon Macs. Capture your microphone, system audio or both. Generate timestamped text and subtitles locally in Telugu, Hindi and English, then jump to a passage for playback.

Run `kt` in Terminal or Ghostty from any directory. No account, API key or running server is needed. Audio stays on the Mac. Make sure participants are aware and recording is allowed before you start.

## Install

Use macOS 14.4 or newer on Apple silicon with Xcode Command Line Tools and Homebrew. The first install downloads the speech engine and about 550 MiB of model weights. It verifies the model checksums before building.

```sh
brew install cmake python ffmpeg
git clone https://github.com/amoghnath/kt-audio.git
cd kt-audio
./install.sh
export PATH="$HOME/.local/bin:$PATH"
kt doctor
```

Make sure your FFmpeg installation includes `ffplay`. If needed, add the PATH line to your shell profile. The optional Voice Memos app has separate setup instructions below.

## First call

1. Connect the headphones and microphone you want to use. Choose the mic under **System Settings → Sound → Input**. The app uses that input even if the meeting app is muted.
2. Run `kt check --both`. Grant microphone and system audio access if prompted. Speak while something plays on the Mac. Both meters should move over five seconds. The check writes no file. Run it again after granting permissions if needed.
3. Run `kt record "Login API" --both --lang te`. Wait for the elapsed time and moving meters. Keep the terminal open. Press **Enter** or **Ctrl+C** once to finish. The command saves audio first, then runs local transcription.
4. Use `kt read` to see the transcript. Run `kt play --from 01:30` to listen from a timestamp. Press **Ctrl+C** to stop playback.

## Commands

| Command | What it does |
| --- | --- |
| `kt record "Demo"` | Record the default microphone with automatic language detection. |
| `kt record "Team handover" --both --lang hi` | Include your voice and all Mac sound for a Hinglish KT. |
| `kt record "Webinar" --system --lang en` | Record only audio playing through the Mac. |
| `kt record "Quick test" --duration 10 --no-transcribe` | Make a ten-second microphone recording. |
| `kt list` | List sessions, newest first. The numbers change as you record. |
| `kt read 2` | Print the latest transcript for the second session in the list. |
| `kt play 2 --from 03:15 --speed 1.5` | Play at 1.5× from three minutes and fifteen seconds in. |
| `kt transcribe 2 --lang te --prompt "SQLite, Redis, Nuxt"` | Reprocess with Telugu as the main language and technical spelling hints. |
| `kt transcribe ~/Downloads/demo.mp4 --lang hi` | Import the first audio stream into your library, preserving the original. |
| `kt doctor` | Check tools, the default input and mic permission without capturing audio. |
| `kt record --help` | View recording options. |

Omit the number for the latest session, or supply a unique part of its title. Times accept seconds, MM:SS or HH:MM:SS. Playback speed ranges from 0.5× to 2×. Use headphones for `--both` to avoid echo. Both `--system` and `--both` include other apps, such as notification sounds. Mac capture uses a private [Core Audio tap](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) and leaves your output routing alone.

## Languages and files

[Dragonfly](https://huggingface.co/balasriharsha/dragonfly) runs locally via [whisper.cpp](https://github.com/ggml-org/whisper.cpp) with Metal acceleration. Use `--lang te` for Telugu mixed with English, `hi` for Hindi mixed with English or `en` for English. Auto-detection runs per passage. Try setting the main language explicitly if auto gets it wrong. Expect Telugu and Devanagari script with English terms in Latin letters. Check names, numbers and code against the audio. The [Silero speech detector](https://huggingface.co/ggml-org/whisper-vad) estimates passage boundaries. Timestamps are approximate, and the combined recording has no speaker labels.

Each session has a private folder under `~/Music/KT/`. Set `KT_DIR` to use a different local library. Each folder holds `audio.m4a`, `transcript.<language>.txt` and `transcript.<language>.srt`. A successful repeat for the same language replaces those transcript files. A different language produces a separate pair. The recording survives interrupted transcription. If audio conversion fails, keep the original `capture.caf`. You can play or transcribe that session with its list number.

## Troubleshooting

- If a meter stays empty, check **System Settings → Privacy & Security → Microphone** and **Screen & System Audio Recording** for your terminal or KT Audio. Reopen the terminal if macOS requests it. Check Sound → Input and run `kt check --both` again while speaking and playing sound.
- If the Mac has no audio to include, use `kt record` without `--both`. If you change audio devices during a call, stop and restart recording with the new inputs.
- If Metal fails, run `KT_CPU=1 kt transcribe` for the latest recording. If the audio is very quiet and speech detection finds nothing, listen with `kt play` and check input volume before the next session.
- If the command is missing in a different shell, run `~/.local/bin/kt` or add `~/.local/bin` to PATH.

## Rebuild

The installer targets Apple silicon, macOS 14.4 or later and Xcode Command Line Tools. It uses Python 3, CMake, Git and FFmpeg with ffplay. Run `./install.sh` from this directory to fetch missing build inputs, verify model hashes and install to `~/.local/share/kt` with a link at `~/.local/bin/kt`. Once installed the CLI runs independently of this source directory. `./tests/smoke.sh` uses a sample speech file and simulated input buffers with silent playback. It does not request microphone or system audio access.

## Apple Voice Memos

After installing the CLI, build and install the optional sync app from the project directory.

```sh
./build-memos.sh
mkdir -p "$HOME/Applications"
ditto ".build/KT Memo Sync.app" "$HOME/Applications/KT Memo Sync.app"
open "$HOME/Applications/KT Memo Sync.app"
```

Open **KT Memo Sync** in your home Applications folder. Choose all local recordings or titles containing the word KT. In the macOS folder picker, select `~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings`. If needed, press Shift-Command-G to paste that path. The app reads the Voice Memos index and leaves the originals in place. After successful setup, it checks for local recordings every two minutes while you are signed in. Reopen the app to stop future copies or change the selection. The most recent check is logged at `~/Music/KT/.memo-sync-status`.

Copies are independent. Deleting a memo in Voice Memos does not remove a KT copy. Edited audio can produce a new copy. A deleted KT copy can be imported again while its original remains available. The importer relies on the local Voice Memos database format, which can change with macOS updates.

If macOS blocks access, drag selected memos from Voice Memos into `~/Music/KT` in Finder. The CLI recognizes loose M4A files as well as its standard recording folders. Use `kt list`, then `kt transcribe 1` to transcribe recording number 1. No automatic transcription runs when you copy a memo.

## Development

Run `./tests/smoke.sh` after installation to check the audio pipeline and `./tests/memos.sh` to verify filtering and duplicate handling with a temporary database. To run inference on the CPU, set `KT_CPU=1`. The Voice Memos helper always targets `~/Music/KT`, even when the CLI uses a custom library.
