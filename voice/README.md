# Max’s signature voice preview

Listen to the [voice reference](reference/max-v1.wav), [greeting](review/welcome.wav), [celebration](review/celebration.wav) and [concerned reply](review/concern.wav). The reference is an original synthetic voice. VoiceDesign created it from a written description. New replies use the pretrained Qwen3-TTS 1.7B Base model with that same recording and transcript. Keeping both fixed preserves the identity across sessions. No training or recording of a person is required. [Qwen voice design and cloning](https://github.com/QwenLM/Qwen3-TTS)

## Run locally on Apple Silicon

From the repository root, run the following on a Mac with Metal and either uv or Python 3.11. The setup installs the tested MLX stack and downloads two pinned checkpoints. Allow about 7 GB for model files, plus the Python environment and download cache. [Official VoiceDesign checkpoint](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign) · [MLX Base checkpoint](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit)

```sh
bash voice/setup.sh
cd voice
export MAX_QWEN_MODEL="$PWD/.runtime/models/Base-4bit"
export HF_HUB_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1
export MAX_QWEN_WORKER_TOKEN="$(openssl rand -hex 32)"
.runtime/venv/bin/uvicorn server:app --host 127.0.0.1 --port 8790 --no-access-log
```

Use one server process per GPU. One dedicated thread owns the model. Four callers can be admitted together, including the active caller. Each has a bounded output queue. A full worker returns HTTP 429. A cancelled request releases the queued work or ends active generation at the next chunk boundary. Input is limited to 1,000 characters and output to 90 seconds.

## Connect a preview build

Configure the existing Max gateway with the worker origin in `MAX_QWEN_WORKER_URL` and the same private `MAX_QWEN_WORKER_TOKEN`. For a local gateway use `http://127.0.0.1:8790`. For a hosted Supabase Edge Function use a reachable HTTPS origin with a private upstream and response buffering disabled. Keep the token in the gateway and worker secret stores. Use the project’s existing staging deployment workflow. [Max Supabase setup](../docs/SUPABASE_SETUP.md)

The iPhone calls Max’s existing `/v1/speech` endpoint. The gateway verifies the Supabase session, subscription or demo access, AI consent and voice quota. Only the reply text and a worker credential reach inference. The worker streams 24 kHz mono signed 16-bit PCM. It keeps audio and reply text in memory for the request. Disable request-body logging at the hosting proxy as well.

For an internal TestFlight archive, check the latest processed and processing builds in App Store Connect. Set `MAX_BUILD_NUMBER` to an unused, higher number for this version and run `bash ios-swift/scripts/archive-beta.sh ios-qwen-preview` with signing and the beta API configured as described in [Apple devices setup](../docs/APPLE_DEVICES_V1.md). Verify a live, signed-in phone conversation against the staging worker before uploading the signed archive as TestFlight Internal Only. In **Settings → Assistant → Spoken replies**, choose **Max signature voice (preview)**. A build without this setting uses the existing production choices by default. Someone who selected the preview sees a text notice if the service fails. They can deliberately switch back in Settings.

In the foreground, continuous conversation listens again after playback drains. Speaking over Max uses echo-cancelled microphone energy where iOS grants microphone access and the audio route supports voice processing. Tapping the orb also interrupts a reply. The Action Button, Lock Screen and Dynamic Island use Max’s existing authorized intent and Live Activity flow, with coarser state and level updates. iOS controls activation, authentication and background time. [Max Island voice behavior](../docs/ISLAND_VOICE.md)

## Measurements

On an M4 Mac with 16 GB unified memory, loading the 4-bit Base checkpoint took 3.45 seconds. The first utterance produced its first audio chunk in 1.92 seconds after loading. Two subsequent utterances each took 0.51 seconds. Peak MLX allocation was 3.92 GB for synthesis and 7.60 GB for the one-time VoiceDesign step. The three review clips ran at 0.51–0.98 times their audio duration and contained zero clipped samples. An independent, offline Whisper base.en pass transcribed all 32 words in the three replies and all 20 words of the reference correctly. The samples are available for a listener to judge expressiveness and consistency. [Synthesis timings](review/samples.json) · [VoiceDesign measurements](review/design.json) · [Transcriptions](review/intelligibility.json)

Using the Base model’s speaker encoder, cosine similarity to the original voice reference was 0.976 for the greeting, 0.987 for the celebration and 0.988 for the concerned reply. This measures consistency in the model’s voice representation. Listening to the recordings provides the check on breath, pacing and emotional delivery. [Speaker measurements](review/similarity.json)

A separate loopback HTTP test used the real Max gateway, MLX worker, model and reference, with test account, subscription and quota responses. The client received its first PCM in 0.85 seconds. After cancelling another reply midstream, its next reply began in 0.63 seconds. These figures exclude internet, chat generation, speech recognition and iPhone output latency. [Gateway measurements](review/gateway.json)

From `voice/`, run `.runtime/venv/bin/python -m unittest test_server` for worker checks. With the local worker running and its token available to the local process, `MAX_QWEN_WORKER_URL=http://127.0.0.1:8790 node verify_gateway.mjs` exercises the real model through the gateway after `npm ci --prefix ../backend`. To generate another review set without altering the reference, run `.runtime/venv/bin/python review_voice.py samples "$MAX_QWEN_MODEL" --output .runtime/review`.

## iPhone and regression checks

Before this integration, the voice preview reported that all four voice tests passed on a physical iPhone 17 Pro Max running iOS 27.2.1. A separately signed QA host ran Max’s conversation logic and real audio engine. The tests played two Qwen recordings, measured output levels, returned to listening, interrupted playback, rejected stale audio and checked the text-only error path. Recognition input, chat responses and the phone’s network audio were supplied by fixtures. The repeatable tests are in [SignatureSpeechTests.swift](../ios-swift/Tests/SignatureSpeechTests.swift).

The preview’s iOS simulator suite passed 130 tests on iOS 26.5. One optional screenshot capture was skipped. The backend passed 80 Node tests, two Deno transport tests and two Python worker tests. Both Supabase Edge entry points passed type checking. The regular unsigned iOS Release build, including its widget and Live Activity extensions, compiled with the preview flag off.

Live testing still needs a staging account and reachable worker to measure the complete phone-to-service path. A human conversation should check the opening words after an interruption, speaker and Bluetooth echo, perceived voice quality, and an invocation from the Action Button or Lock Screen during a Live Activity. The reference and recordings are ready for that review. Production continues to use its existing voice selection.
