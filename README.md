# LocAI

**A private, local-first AI assistant for macOS and iOS.** Built with Swift, SwiftUI, [MLX](https://github.com/ml-explore/mlx-swift), and [llama.cpp](https://github.com/ggml-org/llama.cpp). Language models run entirely on your device, and you can fine-tune MLX models there too—on a Mac or on an iPhone.

- No accounts, no telemetry, and no required cloud APIs. Works fully offline once a model is downloaded.
- Supports both **MLX** model folders (with Apple Silicon GPU acceleration and LoRA/QLoRA adapters) and **llama.cpp (GGUF)** single or split `.gguf` files.
- On-device **LoRA / QLoRA fine-tuning** with the MLX Swift training loop, from dataset file to a usable adapter in a few taps.
- **Chat profiles**, **rolling context compression**, and **paged on-disk conversation history** for long sessions.
- Optional **local memory** that recalls relevant facts from earlier chats, with no embedding model and no network.
- Optional **reasoning mode** toggle for supported MLX models and collapsible `<think>` blocks in chat.
- Optional **terminal access** (macOS) and **web search / page reading** (off by default, opt-in per setting/command).
- Optional **local OpenAI-compatible API server** on macOS (`127.0.0.1:1234`).
- Interface in English, Russian, Ukrainian, and Polish.

## Contents

1. [Features](#features)
2. [Requirements](#requirements)
3. [Build and run](#build-and-run)
4. [Quick start](#quick-start)
5. [Fine-tuning in depth](#fine-tuning-in-depth)
6. [Memory budget and runtime settings](#memory-budget-and-runtime-settings)
7. [Chat profiles, history, and local memory](#chat-profiles-history-and-local-memory)
8. [Terminal access (macOS)](#terminal-access-macos)
9. [Web search and local API server](#web-search-and-local-api-server)
10. [Where your data lives](#where-your-data-lives)
11. [Architecture](#architecture)
12. [Testing](#testing)
13. [Troubleshooting](#troubleshooting)
14. [Limitations and known issues](#limitations-and-known-issues)
15. [Roadmap](#roadmap)
16. [License](#license)
17. [Credits](#credits)

## Features

### Chat and local inference

- **Dual inference backends**:
  - **MLX** (`MLXChatBackend`): runs MLX model folders on Apple Silicon GPU, supports LoRA/QLoRA adapters, and supports Jinja `enable_thinking` templates.
  - **llama.cpp (GGUF)** (`LlamaCppChatBackend`): runs single-file and multi-part split `.gguf` models via `LlamaSwift`.
- Streaming responses with immediate cancellation via **Stop**.
- Multi-byte characters (Cyrillic, emoji) split across tokens are buffered until complete so streamed replies never show replacement glyphs (`U+FFFD`).
- **Thinking / reasoning blocks**: `<think>...</think>` reasoning is separated from the final reply by `AssistantOutputParser` and displayed in a collapsible **Thinking** section inside the chat bubble. On MLX, templates that already open `<think>` inside the generation prompt are handled too. For MLX models whose chat template supports `enable_thinking`, Settings exposes an **Enable reasoning** toggle.
- **Generation controls** in Settings: Temperature, Top P, Top K, and Repetition penalty.
- **Dynamic context & response budget**: available response tokens scale to the remaining context window (`contextLength - promptTokens - reserve`). A live token counter tracks context usage using a fast estimator (~4 characters per token, never below word count).
- **System prompt**: editable per profile in Settings. When a LoRA adapter was trained with its own system prompt, that prompt automatically takes precedence while the adapter is loaded.

### Model manager

- Search Hugging Face directly inside the app for either **MLX** (`mlx-community` sorted first) or **GGUF** repositories (including split GGUF shard sets).
- Curated quick-pick list of compact models suited for 8 GB devices (Llama 3.2 3B, Qwen2.5 3B & 7B, Phi-3.5 mini, Gemma 2 2B).
- Byte-level download progress powered by `URLSessionDownloadTask` (`DownloadTaskRunner`). On iOS the idle timer is disabled while downloads run.
- Keep multiple models and LoRA adapters installed, switch between them, inspect compatibility notices, and delete items with confirmation.

### On-device LoRA / QLoRA fine-tuning (Tuning tab)

- Trains adapter weights only; the base model is never modified.
- **QLoRA is automatic** when the base MLX model is quantized (e.g. `4-bit`); full-precision bases run standard LoRA.
- Uses the MLX Swift training loop with a validation split and Adam optimizer. LoRA layers, batch size, iterations, learning rate, and system prompt are configurable.
- Supports `.json`, `.jsonl`, and `.txt` datasets across six schemas (`text`, `prompt`/`completion`, `instruction`/`input`/`output`, `question`/`answer`, `input`/`output`, `messages`, plus plain string arrays).
- Live progress for step, loss, speed, and ETA. **Stopping a run early still saves the adapter** trained so far, and weights are checkpointed periodically.
- Unloads the active chat model before training starts to maximize available memory, and optionally exports a copy of the finished adapter.

Details and tuning advice are in [Fine-tuning in depth](#fine-tuning-in-depth).

### Chat profiles, context compression, and memory

- **Profiles**: create, rename, switch, and delete chat profiles in Settings. Each profile stores its own system prompt, last loaded model, archived conversation history, and semantic memory store.
- **Rolling summarization & memory extraction**: when active prompt tokens grow large, older turns are summarized into continuity context, and durable facts can be extracted into semantic memory before older turns are moved to the on-disk archive.
- **Paged history**: archived turns stay off RAM and can be browsed page by page via the history sheet in Chat.
- **Lexical memory**: cosine similarity over lowercase words and character trigrams (no embedding model required, works offline in any UI language).

### Optional tools & local server

- **Terminal access (macOS only)**: off by default and reset on every launch; runs `/bin/zsh` commands via `<terminal>...</terminal>` with per-command confirmation (or optional auto-approve), timeout, and truncated output.
- **Internet access (web search and page reading)**: off by default; allows up to 2 web actions per reply, each either a DuckDuckGo HTML search via `<web_search>...</web_search>` or a page read via `<web_fetch>URL</web_fetch>`. Results come back as untrusted context with numbered source citations. Loopback and private-network addresses are never fetched.
- **Local OpenAI-compatible API server (macOS only)**: optional loopback HTTP server (`127.0.0.1:1234`) exposing `GET /v1/models` and `POST /v1/chat/completions` with Bearer token auth and tool-call formatting.

### Interface & privacy

- Native SwiftUI with the `@Observable` macro across macOS and iOS from one codebase.
- Four tabs: **Chat**, **Models**, **Settings**, and **Tuning**.
- Four UI languages: English, Russian (`Русский`), Ukrainian (`Українська`), and Polish (`Polski`), with automatic system locale detection and English fallback.
- Models, adapters, profiles, chat archives, and semantic memory stay on your device. No analytics or accounts. Network traffic occurs only when searching/downloading from Hugging Face (`huggingface.co`) or when you explicitly enable **Internet access**.

## Requirements

- An Apple Silicon Mac, or an iPhone / iPad with an Apple Silicon chip.
- Xcode with macOS 26 / iOS 26 SDKs (current deployment targets: **macOS 26.0** and **iOS 26.5**, adjustable in project settings).
- MLX requires a Metal GPU and `llama.xcframework` targets Apple Silicon device/macOS slices, so the **iOS Simulator is not supported**. Use **My Mac** or a physical iOS/iPadOS device.
- On iOS the app requests the **Increased Memory Limit** entitlement (`LocAI/LocAI.entitlements`) for loading larger models.
- Free disk space: roughly 2 GB per 3B 4-bit model, 4 GB+ for 7B models.

| Device RAM | Comfortable choice |
| --- | --- |
| 8 GB (MacBook Air, iPhone Pro) | 1.5B to 3B models in 4-bit, batch size 1 for training |
| 16 GB | Up to 7B in 4-bit |
| 24 GB+ | Larger models and longer context windows |

## Build and run

```bash
git clone https://github.com/tarsonov-cdv/LocAI.git
cd LocAI
open LocAI.xcodeproj
```

1. Wait for Xcode to resolve the Swift packages (`mlx-swift-examples` / `mlx-libraries`, `mlx-swift`, `swift-transformers`, `llama.swift`, etc.).
2. Select the `LocAI` target, open **Signing & Capabilities**, and choose your own development team.
3. Choose **My Mac** or a connected iPhone / iPad as the run destination.
4. Press Run (`Cmd+R`).

Notes:

- The macOS build runs **without App Sandbox** so terminal commands can inspect files outside the container. If you do not need the terminal tool, you can re-enable App Sandbox; LocAI detects sandbox status and keeps working.
- If an earlier sandboxed macOS build already downloaded models, an unsandboxed build automatically reuses that legacy container directory if the standard folder does not exist yet.
- If you see `"The MLX backend package is not linked"`, verify that package resolution finished and that the `MLXLLM` and `MLXLMCommon` products of `mlx-swift-examples` are linked to the `LocAI` target (`MLXOptimizers` and `Tokenizers` come in transitively via `mlx-swift` and `swift-transformers`).

## Quick start

1. Open the **Models** tab, choose **MLX** or **llama.cpp (GGUF)**, pick or search for a model, and download it.
2. Load the downloaded model from the **Installed** list. The header shows the active model, backend, and any applied LoRA adapter.
3. Open **Chat** and send a message. The bar beneath the header tracks estimated context token usage.
4. Open **Settings** to manage chat profiles, adjust memory budget, context window, sampling parameters, reasoning mode (for supported MLX models), web search, terminal access, or the local API server.
5. Open **Tuning** to fine-tune a local MLX model with a `.json`, `.jsonl`, or `.txt` dataset, then apply the saved adapter in **Models**.

Suggested first fine-tune on an 8 GB device: a 1.5B–3B 4-bit MLX model, batch size `1`, `4`–`8` LoRA layers, `100` iterations, learning rate `1e-5`.

## Fine-tuning in depth

### What happens when you press Start

1. The dataset file, MLX model folder, and hyperparameters are validated.
2. Examples are parsed, **shuffled**, and split into training and validation sets.
3. Any currently loaded chat model is unloaded to free GPU/unified memory, and the selected base model is loaded for training.
4. LoRA layers are attached to the attention layers of the **last N transformer blocks**.
5. The MLX Swift training loop runs with the Adam optimizer, reports progress, runs periodic validation, and saves checkpoints.
6. The final adapter and `locai_adapter.json` metadata are written to `<models folder>/adapters/<model>-<timestamp>/` (plus an optional export folder copy). Stopping early still saves the weights trained so far.

### Dataset formats

Supports `.jsonl` (one JSON value per line; malformed lines are skipped), `.json` (array of examples, or an object with a `data` or `examples` array), and `.txt` (one example per non-empty line):

| Schema | Example | Rendered as |
| --- | --- | --- |
| `text` | `{"text": "Any text"}` | Text as is |
| `prompt` + `completion` | `{"prompt": "Hi", "completion": "Hello"}` | One user turn + one assistant turn |
| `instruction` (+ `input`) + `output` | `{"instruction": "Translate", "input": "cat", "output": "кіт"}` | User turn joins `instruction` and `input` with a newline |
| `question` + `answer` | `{"question": "2+2?", "answer": "4"}` | One user turn + one assistant turn |
| `input` + `output` | `{"input": "Hi", "output": "Hello"}` | One user turn + one assistant turn |
| `messages` | `{"messages": [{"role": "user", "content": "Hi"}, {"role": "assistant", "content": "Hello"}]}` | Multi-turn conversation (`system`, `user`, `assistant`) |
| Plain strings | `["one example", "another"]` | Each non-empty string as is |

Chat-style examples are formatted as ChatML with `<|im_end|>` turn markers. If a `messages` example includes its own `system` message, it overrides the Tuning tab's system prompt.

### Hyperparameters

| Setting | Default | Notes |
| --- | --- | --- |
| LoRA layers | `4` | Applied to the last N blocks (try `4`–`8` on 8 GB devices) |
| Batch size | `1` | Increase only if memory allows |
| Iterations | `100` | Optimizer steps |
| Learning rate | `1e-5` | Fixed Adam learning rate |
| System prompt | `"Answer briefly and informally, as in personal correspondence."` | Saved in `locai_adapter.json` and reused during chat |

### Using an adapter

- Adapters are strictly tied to the base model they were trained on; LocAI checks base-model compatibility before loading and shows a notice in **Models** on mismatch.
- Compatible adapters are recreated and applied automatically when you load the base model.

## Memory budget and runtime settings

The **Memory budget** slider in Settings defaults to **6.0 GB on macOS** and **3.0 GB on iOS**.

- For **MLX**, it sets `GPU.set(memoryLimit:)` and caps the reusable buffer cache (`min(32 MB, 5% of budget)`).
- For **llama.cpp**, it guides the context length, batch size, and number of offloaded GPU layers (`n_gpu_layers`).
- **Context window** can be set to **Auto** (derived from the memory budget) or overridden explicitly (`2,048` to `32,768`).

| Budget | Auto context | Auto batch size | Auto GPU layers (GGUF) |
| --- | --- | --- | --- |
| `<= 4 GB` | `2,048` | `256` | `16` |
| `<= 6 GB` | `4,096` | `384` | `24` |
| `<= 8 GB` | `4,096` | `512` | All (`-1`) |
| `> 8 GB` | `8,192` | `512` | All (`-1`) |
| Forced swap | `2,048` | `128` | `0` (CPU) |

**Forced swap mode** disables MLX's memory/cache limits (and sets `gpuLayers = 0` for GGUF) so larger models can load at the cost of much slower generation.

## Chat profiles, history, and local memory

- **Profiles** (`profiles.json`): each profile maintains its own system prompt, associated model path, semantic memory file, and archived chat history.
- **Context compression**:
  - When active prompt tokens exceed 75% of the context window, older active turns are condensed into a rolling `conversationSummary` using the loaded model (`thinkingEnabled: false`).
  - Once active + summary tokens reach the **Compress context after** threshold (default `2,000` tokens, configurable `500`–`8,000`), durable facts are extracted into semantic memory and older messages are archived to disk (`ConversationArchive`), leaving only the latest turn in RAM while keeping older turns browsable in **History**.
- **Semantic memory** (`SemanticMemoryStore`):
  - Stores up to **200** entries using lowercase word + character-trigram cosine similarity (threshold `0.12`, top 3 matches injected as private reference context).
  - Works offline in any language, even before a model is loaded, and can be toggled off or cleared per profile in Settings.

## Terminal access (macOS)

Available on macOS only (hidden on iOS where spawning processes is not permitted).

- **Off on every launch**: `terminalEnabled` and `terminalAutoApprove` are intentionally never persisted.
- When active, the model can emit `<terminal>command</terminal>`. LocAI stops generation at the closing tag, prompts you to **Run** or **Deny** (unless auto-approve is enabled), executes `/bin/zsh -l -c <command>` with stdin closed and `TERM=dumb`, `NO_COLOR=1`, `PAGER=cat`, `GIT_TERMINAL_PROMPT=0`, and feeds `<terminal_output exit_code="...">...</terminal_output>` back to the model (up to `terminalMaxSteps`, default `5`, timeout `5`–`300` s, default `30` s).

## Web search and local API server

### Web search and page reading (Internet access)

- Off by default (`internetEnabled = false`).
- When enabled, the model gets up to **2** web actions per reply. Searches and page reads share this budget, so "search, then read one page, then answer" fits.
- `<web_search>query</web_search>`: `InternetSearchService` queries DuckDuckGo's HTML endpoint (`html.duckduckgo.com`, with the lite endpoint as fallback), extracts up to 5 titled links and snippets, and injects them as `<web_search_results>` untrusted reference context.
- `<web_fetch>URL</web_fetch>` (aliases `<read_website>` and `<web_read>`): downloads an `http(s)` page, strips scripts, styles, and markup, and injects up to 8,000 characters as `<web_page_content>` untrusted reference context. Responses over 2 MB are rejected.
- Fetching refuses `localhost`, `.local` / `.internal` names, loopback, link-local (including the `169.254.169.254` cloud metadata address), and private-range addresses (`10.x`, `172.16-31.x`, `192.168.x`, IPv6 `fc00::/7` and `fe80::/10`). HTTP redirects are not re-checked against this list.

### Local API server (macOS only)

- Start or stop from **Settings → Local API server** (listens on `127.0.0.1:1234`).
- Requires `Authorization: Bearer <token>` (generated per launch and shown in Settings alongside a ready-to-copy client config snippet).
- Endpoints:
  - `GET /v1/models`
  - `POST /v1/chat/completions` (supports `messages`, `max_tokens`, `temperature`, `top_p`, `tools`, and `stream: true` SSE responses).

## Where your data lives

Under `~/Library/Application Support/LocAI/` (or the app container on iOS / sandboxed macOS):

```text
LocAI/
├── models/
│   ├── mlx/                          # MLX model folders (config.json, tokenizer, *.safetensors)
│   ├── gguf/                         # Downloaded GGUF files (including split shards)
│   └── adapters/                     # LoRA / QLoRA adapters, one folder per training run
├── Conversations/
│   └── <profileID>/
│       └── chunk-*.json              # Paged archived chat history
├── profiles.json                     # Chat profiles (name, model path, system prompt)
├── semantic-memory.json              # Default profile semantic memory (up to 200 entries)
└── semantic-memory-<profileID>.json  # Per-profile semantic memory for additional profiles
```

The models directory can be changed in Settings; adapters follow it.

## Architecture

```text
SwiftUI Views  (ChatView, ChatHistoryView, ModelsView, SettingsView, TuningView)
      │
   AppState  ──  AppSettings, ModelManager, SemanticMemoryStore, ConversationArchive
      │
  ChatBackend protocol
      ├── MLXChatBackend       (MLX / MLXLLM, LoRA/QLoRA adapters, enable_thinking)
      └── LlamaCppChatBackend  (LlamaSwift / llama.cpp GGUF inference)

LoRATrainingManager    (MLX Swift training loop, dataset loader, adapter export)
AssistantOutputParser  (streaming <think>...</think> separation)
HuggingFaceService     (HF repo search & download via DownloadTaskRunner)
InternetSearchService  (DuckDuckGo HTML search, page fetch & <web_search>/<web_fetch> tool parsers)
TerminalService        (macOS-only zsh runner & <terminal> tool parser)
LocalAPIServer         (macOS-only loopback OpenAI-compatible HTTP server)
```

### Source layout

```text
LocAI/
├── LocAI.xcodeproj
├── LocAI/
│   ├── LocAI.entitlements
│   └── Sources/
│       ├── LocAIApp.swift
│       ├── Models/          # AppSettings, ChatMessage, ChatProfile, LoRAAdapter, ModelInfo
│       ├── Services/        # AppState, ChatBackend, MLXChatBackend, LlamaCppChatBackend,
│       │                    # AssistantOutputParser, LoRATrainingManager, ModelManager,
│       │                    # HuggingFaceService, DownloadTaskRunner, SemanticMemoryStore,
│       │                    # ConversationArchive, InternetSearchService, TerminalService,
│       │                    # LocalAPIServer, TokenEstimator, IdleTimerManager
│       ├── Views/           # ContentView, ChatView, ChatHistoryView, ModelsView,
│       │                    # SettingsView, TuningView, GlassComponents
│       └── Localization/    # Loc, LocExtras
└── LocAITests/              # Unit tests (Swift Testing)
```

## Testing

Unit tests use [Swift Testing](https://developer.apple.com/xcode/swift-testing/) in `LocAITests`:

```bash
xcodebuild test -scheme LocAI -destination 'platform=macOS'
```

Use `xcodebuild`, not `swift test`, so MLX Metal shaders compile properly.

| Test suite | Coverage |
| --- | --- |
| `TokenEstimatorTests` | Character/word estimation, Cyrillic, message totals |
| `TerminalCommandParserTests` | Complete/unclosed/empty `<terminal>` blocks, code fences, `$ ` prefix |
| `AssistantOutputParserTests` | `<think>...</think>` stripping, split chunks, unfinished thinking blocks |
| `MLXThinkingSupportTests` | `chat_template.jinja` / `chat_template.json` / `tokenizer_config.json` detection & prompt-opened `<think>` handling |
| `TrainingDatasetLoaderTests` | All dataset schemas, ChatML formatting, malformed JSONL lines, `.json` wrappers, `.txt` |
| `DatasetSplitTests` | Shuffled train/validation splits and minimum batch checks |
| `TrainingConfigurationTests` | Missing files and hyperparameter validation |
| `SemanticMemoryStoreTests` | 200-entry cap, field limits, persistence, clearing, retrieval relevance |
| `InternetSearchToolTests` | `<web_fetch>` tag parsing, URL validation (local/private hosts blocked), readable-text extraction |

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| `"The MLX backend package is not linked"` | Let Xcode finish resolving packages and link `MLXLLM` and `MLXLMCommon` to the `LocAI` target |
| Build fails on iOS Simulator | Not supported: MLX requires a Metal GPU and `llama.xcframework` lacks a simulator slice. Build for **My Mac** or a physical device |
| Training stops with `"MLX failed ... did not provide a detailed reason"` | Usually memory pressure. Use a 4-bit model, batch size `1`, fewer LoRA layers, and close other apps |
| `"The dataset has N examples, but batch size B needs at least M"` | Add examples or lower batch size so both train and validation splits fill at least one batch |
| `"No training examples were found"` | Check the dataset schema against [Dataset formats](#dataset-formats) |
| Permission denied on dataset/export path | Use the **Open…** file/folder picker rather than typing a path |
| Adapter base-model mismatch notice | Load the exact base model the adapter was trained on |
| Models "disappeared" after changing sandbox settings | Check **Models folder** in Settings; sandboxed builds store files inside the app container |
| `Could not find test host` when running tests | Select **My Mac** as the run destination |
| Slow inference | Lower memory pressure, use a smaller 4-bit quant, or disable **Force swap** |

## Limitations and known issues

- **GGUF models do not expose the reasoning toggle**: `LlamaCppChatBackend` uses `llama_chat_apply_template`, which does not pass Jinja `enable_thinking` kwargs.
- **Training template is fixed to ChatML (Qwen style)**: non-ChatML model families still use their native chat template during inference, but fine-tuning examples are rendered as ChatML.
- **Training does not mask user/system turns**: loss is computed over the full rendered ChatML example.
- **Fine-tuning small (1.5B–3B) models teaches style/tone rather than new facts**.
- **Lexical memory** matches overlapping words and character trigrams, not semantic paraphrases, and caps at 200 entries per profile.
- **Token counts are estimates** (~4 chars/token) for fast UI feedback rather than exact per-model tokenizer counts.
- **Terminal & web search output are truncated** to fit the active context window.
- **High deployment targets** (`macOS 26.0`, `iOS 26.5`) unless lowered in project settings.

## Roadmap

- [x] llama.cpp backend for GGUF inference
- [ ] Dataset validation and de-duplication on import, with a report of skipped lines
- [ ] Assistant-only loss masking for training
- [ ] Per-model-family chat templates for training
- [ ] Generation statistics (tokens/sec)
- [ ] Model metadata viewer
- [ ] Conversation export
- [ ] Custom model repositories

## License

[PolyForm Noncommercial License 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0/). See [`LICENSE.md`](LICENSE.md).

You can read, run, and modify the code for any noncommercial purpose. Commercial use is not permitted by this license.

## Credits

Built with [MLX](https://github.com/ml-explore/mlx-swift), [MLX Swift examples](https://github.com/ml-explore/mlx-swift-examples), [llama.cpp](https://github.com/ggml-org/llama.cpp), [Hugging Face](https://huggingface.co) model hosting, and SwiftUI.
