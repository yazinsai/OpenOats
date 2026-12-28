# Two backend slots, configured by protocol with presets

Users run models everywhere: on-device, cloud APIs, Ollama, LM Studio, llama.cpp, Tailscale-hosted boxes. 1.x had a dedicated code path per provider (8 LLM, 10 transcription). v2 has exactly two slots, the Transcription backend and the Notes backend, each implemented by a small number of protocol types: Notes is none, OpenAI-compatible, Anthropic, or Gemini; Transcription is on-device, OpenAI-style transcription endpoint, ElevenLabs, AssemblyAI, or Gemini. Named Presets (OpenAI, OpenRouter, Requesty, Ollama, LM Studio, MLX, llama.cpp…) only fill in address and default model, so supporting a new provider is data, not code. Defaults are on-device transcription and no Notes backend, so the typical user never opens these settings.

## Consequences

On-device transcription ships three models, chosen automatically by language: Cohere Transcribe 2.0 Nano for English, French and Spanish, Parakeet v3 for its other European languages, and Whisper large-v3-turbo for everything else. Bark+, Qwen3, Parakeet v2, small Whisper models and Cohere Arabic are dropped.

Nano replaced Parakeet v3 for those three languages in December 2026. On long English meetings and calls (AMI headset and distant mic, Earnings-22; 68.6 k words) it made 18 % fewer errors (WER 16.9 % vs 20.6 %) and dropped less speech, at about 0.8 min per hour of audio on an M4, 2.4 times as long as Parakeet. On FLEURS it was also better in French and Spanish. The other languages Nano knows were left on Parakeet on purpose. OpenOats feeds Nano pieces of at most 30 s cut at quiet points, and decodes a piece again in shorter pieces when Nano loops, runs out of tokens or returns nothing for audible audio.
