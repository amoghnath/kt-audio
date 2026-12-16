# KT Audio

Record meetings on your Mac, get a transcript, and replay any moment. Works with **Telugu, Hindi and English**, including mixed speech. Everything runs locally.

![Sample transcript from kt read](docs/images/transcript.png)

## Install

Needs an Apple silicon Mac on macOS 14.4 or later, [Homebrew](https://brew.sh/) and Apple's command line tools (`xcode-select --install`). Downloads about 550 MiB of speech models.

```sh
brew install cmake python ffmpeg
git clone https://github.com/amoghnath/kt-audio.git
cd kt-audio
./install.sh
```

Follow the PATH step if the installer prints one, then run `kt doctor`. Every item should say **ready**.

## Use

```sh
kt check --both                           # test audio levels, saves nothing
kt record "Login API" --both --lang te    # press Enter to stop
kt read                                   # latest transcript
kt play --from 00:07                      # replay from a timestamp
kt list                                   # older recordings: kt read 2, kt play 2
kt transcribe ~/Downloads/demo.mp4        # existing audio or video
```

- **Source:** `--both` records your microphone and all Mac audio, `--system` only Mac audio. The default is microphone only.
- **Language:** `te`, `hi` or `en`. Leave out `--lang` to detect it.
- **Files:** everything is saved in `~/Music/KT`.

Get permission before recording. Muting yourself in a call does not mute the recorder.

## Apple Voice Memos (optional)

```sh
kt memos
```

Choose which memos to copy, then click **Allow access** on the Voice Memos `Recordings` folder. New memos are copied to `~/Music/KT` every two minutes. Transcribe them with `kt transcribe`. Run `kt memos` again to change or stop this.

If the folder is not already open, press **Shift + Command + G** and paste `~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings`.

## Troubleshooting

- **No sound:** allow your terminal under **System Settings > Privacy & Security**, in both **Microphone** and **Screen & System Audio Recording**.
- **Wrong technical terms:** `kt transcribe --prompt "SQLite, Redis, Nuxt"`
- **GPU error:** `KT_CPU=1 kt transcribe`
- **More options:** `kt --help`

Built on [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [Dragonfly](https://huggingface.co/balasriharsha/dragonfly) and [Silero](https://huggingface.co/ggml-org/whisper-vad). Tests: `./tests/smoke.sh` and `./tests/memos.sh`.
