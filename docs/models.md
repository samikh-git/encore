# Models

Encore uses a model that you choose and pay for. This page covers the connections, voice and the settings in `config.toml`.

## Connections

Choose one in Settings › Model.

| Connection | What it is | What it needs |
|---|---|---|
| Standard | Works with OpenRouter, vLLM (a server for running models yourself) and most other services | Address, a model that reads images, key |
| OpenAI Realtime | Keeps one connection open for voice and vision. Usual address `wss://api.openai.com/v1/realtime`, usual model `gpt-realtime-2.1-mini` | An OpenAI key and a Realtime model |
| ChatGPT plan | Uses your own ChatGPT subscription | A paid plan (Go, Plus, Pro or Business) |

**The ChatGPT plan connection has never worked for real.** It has only been tried on a free account, which was refused. You sign in with **Continue with ChatGPT**. The sign-in is stored in a file only you can read and is sent only to OpenAI. After you hit a usage limit, Encore waits 5 minutes. `tests/chatgpt_signin.py` is a script for trying it.

## The default model

The default is `deepseek/deepseek-v4.1-flash-1214` on OpenRouter. For it, Encore sets a price limit of $0.25 per million input tokens and $1.00 per million output tokens, and prefers fast hosts. A token is a small piece of text. A model you choose yourself has no price limit and stays off OpenRouter's dearer fast lane.

Holo4-35B-A3B on vLLM is planned. It is not there yet.

## Private providers

The switch appears for `openrouter.ai` only. See [privacy](privacy.md#openrouter-and-private-providers).

## Voice

Settings › Voice has **Speech to text**:

- **On this Mac** (default): a SenseVoice model, downloaded once (239 MB). The download is checked against a known checksum.
- **Online service**: your audio goes to the service in `config.toml` under `[asr]`, or the one you set.

## `config.toml`

What you save in the app's Settings overrides the file. That includes Private providers, which the app's switch always sets.

| Setting | Default | Meaning |
|---|---|---|
| `[server] port` | `8790` | Where the agent listens, on `127.0.0.1` |
| `[server] allow_other_apps` | `false` | Let your other programs use the agent |
| `[llm] base_url` | `https://openrouter.ai/api/v1` | Model service |
| `[llm] model` | `deepseek/deepseek-v4.1-flash-1214` | Model name |
| `[llm] api_key_env` | `SKYDIVE_API_TOKEN` | Environment variable that holds the key |
| `[llm] private_providers` | `false` | Only providers that keep nothing |
| `[llm] timeout_s` | `60` | Seconds to wait for the model |
| `[llm] action_max_tokens` | `768` | Longest answer of the fast loop |
| `[llm] reflect_max_tokens` | `6144` | Longest answer of the slow checker |
| `[context] keep_screenshots_min` | `60` | Minutes screenshots are kept |
| `[context] max_screenshots_mb` | `25` | Space screenshots may take |
| `[asr] mode` | `local` | `local` or an online service |
| `[asr] language` | `en` | Speech language |
| `[agent] max_steps_per_task` | `36` | Step limit for a task |
| `[agent] fast_burst_max_steps` | `12` | Steps before the slow checker looks |
| `[agent] allow_slow_bash` | `false` | Shell commands |
| `[learning] enabled` | `true` | Memory on or off |
| `[learning] reflect_after_s` | `20` | Delay before the review after a task |
| `[learning] exact_replay` | `false` | [Recorded tasks](memory.md#exact-replay-off-by-default) |

Environment variables such as `SKYDIVE_API_BASE_URL`, `SKYDIVE_MODEL` and `SKYDIVE_API_TOKEN` also override the file. The agent reads a `.env.local` next to `config.toml`.
