# LocAI

A private, local-first AI assistant for macOS and iOS, built with Swift, SwiftUI and [MLX](https://github.com/ml-explore/mlx-swift). Models run entirely on your device, and you can fine-tune them there too.

- No cloud APIs, no accounts, no telemetry
- Works offline after a model is downloaded
- LoRA / QLoRA fine-tuning on the device itself, on both Mac and iPhone

## Features

**Local inference**
- Streaming chat with MLX models on Apple Silicon (default backend)
- Basic GGUF support through a llama.cpp backend
- Live token counter against the loaded model's context window (estimate, about 4 characters per token)
- Memory-aware settings: GPU memory budget, optional longer replies (up to 4k tokens instead of 512), and an optional forced swap mode that trades speed for the ability to load larger models

**Model manager**
- Download models from Hugging Face inside the app, keep several installed, switch between them, delete with confirmation

**On-device LoRA / QLoRA fine-tuning (Tuning tab)**
- Trains adapter weights only; the base model stays untouched
- QLoRA is automatic on a quantized base model (for example `mlx-community/...-4bit`), plain LoRA on a full-precision one
- Uses the MLX Swift training loop with validation and the Adam optimizer. Learning rate, LoRA layers, batch size and iterations are configurable, and stopping a run still saves the adapter
- Dataset: one `.json`, `.jsonl` or `.txt` file with `text`, `prompt`/`completion`, `instruction`/`output`, `question`/`answer`, `input`/`output` or `messages` entries, split automatically into training and validation sets
- Examples are rendered as ChatML (Qwen-style) with an end-of-turn token; the training system prompt is set in the Tuning tab and saved in the adapter's metadata, and chat uses that same prompt whenever the adapter is loaded
- Adapters are saved to `<models folder>/adapters/<model>-<timestamp>/` (`adapter.safetensors` and `locai_adapter.json`), with an optional extra copy to a folder you choose
- An adapter only works with the base model it was trained on. The chat model is unloaded during training to free memory
- Tested with Qwen2.5-3B-Instruct (4-bit) on an 8 GB MacBook Air and an iPhone 16 Pro Max

**Local memory**
- Saves finished question and answer pairs on the device (up to 200) and adds the most relevant ones to new requests
- Retrieval is lexical: cosine similarity over word and character-trigram features, with no embedding model, so it works in any UI language and before a model is loaded. It matches overlapping wording, not paraphrases without shared words
- Can be turned off or cleared in Settings

**Terminal access (macOS only)**
- Off by default. The model requests a command by writing `<terminal>command</terminal>`, LocAI runs it with `/bin/zsh` and feeds the output back
- Every command needs confirmation unless auto-approve is switched on. Commands run non-interactively with a timeout, closed stdin and truncated output
- The macOS build runs without App Sandbox so the shell can see your files. A model that reads untrusted text can be tricked by instructions hidden in it, so keep confirmation on and read every command before pressing Run
- Not available on iOS, where apps cannot spawn processes

**Interface**
- Native SwiftUI with the Observation framework
- UI languages: English, Russian, Ukrainian, Polish

## Requirements

- Apple Silicon Mac, or an iPhone / iPad with an Apple Silicon chip
- Xcode. Current deployment targets are iOS 26.5 and macOS 26.0 (adjustable in the project settings)
- On iOS the app uses the Increased Memory Limit capability (see `LocAI/LocAI.entitlements`)

## Build

```bash
git clone https://github.com/tarsonov-cdv/LocAI.git
cd LocAI
open LocAI.xcodeproj
```

1. In Signing & Capabilities, choose your own development team.
2. Select a Mac or a real iPhone as the run destination. MLX needs a Metal GPU, so the iOS Simulator is not supported.
3. Build and run.

## Usage

1. Open the model manager, pick a model (Qwen2.5-3B-Instruct 4-bit is a good start on 8 GB devices) and download it.
2. Load the model and chat.
3. To fine-tune, open the Tuning tab, choose a dataset file and a system prompt, set the parameters and start. Pick the finished adapter in the Models tab or press "Use in chat".

Suggested starting point on an 8 GB device: batch size 1, 4 to 8 LoRA layers, a 1.5B to 3B model in 4-bit.

## Recommended models

| Model | Approx. size | Notes |
|-|-|-|
| Llama 3.2 3B Instruct 4-bit | ~2 GB | Fast general assistant |
| Qwen2.5 3B Instruct 4-bit | ~2 GB | Multilingual; used for fine-tuning tests |
| Phi-3.5 Mini 4-bit | ~2 GB | Lightweight reasoning |
| Qwen2.5 7B 4-bit | ~4 GB+ | Higher quality; needs more memory |

## Architecture

```
SwiftUI views
     |
  AppState  --  AppSettings, ModelManager, SemanticMemoryStore
     |
ChatBackend protocol
     |-- MLXChatBackend  (MLX / MLXLLM, LoRA adapter loading)
     |-- LlamaCppChatBackend  (GGUF)

LoRATrainingManager  (MLX Swift training loop, dataset loader, adapter export)
TerminalService      (macOS only)
```

Source layout: `LocAI/Sources/Models`, `Services`, `Views` and `Localization`.

## Limitations

- The ChatML template used for training data is hard-coded for Qwen-style models; other model families need their own template
- A 1.5B to 3B model fine-tuned on informal text picks up style, not facts, and can produce wrong words in less common languages
- llama.cpp support is basic

## Roadmap

- [ ] Generation statistics
- [ ] More llama.cpp backend support
- [ ] Model metadata viewer
- [ ] Conversation export
- [ ] Custom model repositories

## License

[PolyForm Noncommercial License 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0/). See `LICENSE`.

## Credits

Built with [MLX](https://github.com/ml-explore/mlx-swift), MLX Swift examples, Hugging Face model hosting and SwiftUI.
