# KT Audio

Record a meeting on your Mac, read the transcript, and replay any passage by timestamp. KT Audio transcribes **Telugu, Hindi and English** locally, including mixed-language conversations. No API key is required.

![Sample output from kt read showing a login API walkthrough and a deployment step at seven seconds](docs/images/transcript.png)

## 1. Install

You’ll need an **Apple silicon Mac** running **macOS 14.4 or later**, [Homebrew](https://brew.sh/) and access to this repository. 

If you haven’t installed Apple’s command line tools, run `xcode-select --install` first.

Open Terminal and run these commands. The installer downloads about 550 MiB of speech models.

```sh
brew install cmake python ffmpeg
git clone https://github.com/amoghnath/kt-audio.git
cd kt-audio
./install.sh
export PATH="$HOME/.local/bin:$PATH"
kt doctor
```

Look for **ready** beside each tool and model. macOS asks for audio permissions when you first use an input.

![Example kt doctor output with the tools and speech models ready](docs/images/doctor.png)

## 2. Check your audio

```sh
kt check --both
```

Allow microphone and system audio access when prompted. Speak while playing sound on your Mac. Both meters should move during the five-second check. Nothing is saved.

## 3. Record a meeting

```sh
kt record "Login API" --both --lang te
```

Keep Terminal open. Press **Enter** or **Ctrl+C** once to stop. KT Audio saves the recording, then generates a text transcript and SRT subtitles.

| To capture | Use |
| --- | --- |
| Your microphone only | `kt record "Demo"` |
| Your microphone and the call | `kt record "Team handover" --both` |
| Only the sound from your Mac | `kt record "Webinar" --system` |

Omit `--lang` for automatic detection. For mixed speech, try `--lang te` for Telugu with English or `--lang hi` for Hindi with English. Use `--lang en` for English.

> [!IMPORTANT]
> Get permission before recording. Mac audio includes notifications and other apps. Muting yourself in a meeting app leaves the recorder’s microphone active.

## 4. Read and replay

```sh
kt read
kt play --from 00:07
```

These commands use the latest recording. In the sample above, seven seconds takes you to the deployment step. Press **Ctrl+C** to stop playback.

| Task | Command |
| --- | --- |
| Find older recordings | `kt list` |
| Read recording 2 | `kt read 2` |
| Play recording 2 at 1.5× speed | `kt play 2 --speed 1.5` |
| Open audio, transcripts and subtitles in Finder | `open ~/Music/KT` |

## Already have a recording?

Type `kt transcribe` followed by a space, drag an audio or video file into Terminal, then press **Enter**.

```sh
kt transcribe ~/Downloads/demo.mp4 --lang hi
```

You can also drag M4A files into `~/Music/KT`. Run `kt list` to find the recording number, then use `kt transcribe 2` for recording 2.

<details>
<summary><strong>Set up automatic copies from Apple Voice Memos</strong></summary>

Run these commands from the cloned `kt-audio` directory after installing the CLI.

```sh
./build-memos.sh
mkdir -p "$HOME/Applications"
ditto ".build/KT Memo Sync.app" "$HOME/Applications/KT Memo Sync.app"
open "$HOME/Applications/KT Memo Sync.app"
```

1. Choose **All Voice Memos** or **Only titles containing KT**.
2. Press **Shift + Command + G** in the folder picker and paste `~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings`.
3. Click **Allow access**. Run `kt list` to see the copies.

The app checks every two minutes while you’re signed in. It copies local recordings to `~/Music/KT` and leaves transcription to you. Deleting an original leaves the copy intact. Reopen **KT Memo Sync** to change or stop syncing.

</details>

<details>
<summary><strong>Troubleshooting</strong></summary>

- **Command missing in a new terminal?** Add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` if you use zsh.
- **Silent input?** Check **System Settings → Sound → Input**. Under **Privacy & Security**, check **Microphone** and **Screen & System Audio Recording**, then rerun `kt check --both`.
- **Wrong technical terms?** Try `kt transcribe --lang te --prompt "SQLite, Redis, Nuxt"`. A successful retry replaces the transcript for that language.
- **GPU error?** Run `KT_CPU=1 kt transcribe` to retry on the CPU.
- **Need more options?** Run `kt --help` or `kt record --help`.

</details>

<details>
<summary><strong>How it works and how to test it</strong></summary>

[Dragonfly](https://huggingface.co/balasriharsha/dragonfly) runs through [whisper.cpp](https://github.com/ggml-org/whisper.cpp) with Metal acceleration. [Silero](https://huggingface.co/ggml-org/whisper-vad) estimates passage timestamps. Combined audio has no speaker labels.

Run `./tests/smoke.sh` for simulated capture, transcription and silent playback. Run `./tests/memos.sh` to check filtering and duplicate handling with a temporary database. Set `KT_DIR` to change the CLI library. Voice Memos sync always uses `~/Music/KT`.

</details>
