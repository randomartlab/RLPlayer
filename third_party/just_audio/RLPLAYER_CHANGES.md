# RLPlayer Android media transport

Based on just_audio 0.10.6 (license preserved).

- Android progressive/HLS/DASH uses Media3 + a shared OkHttp connection pool, HTTP/2 when supported, native Range requests and system proxy selection. The fork declares Media3 1.6.1; the current app dependency graph resolves 1.9.2 (confirmed by Android playback logs).
- One process-wide SimpleCache in application cache storage; LRU limit 256 MiB.
- Cached spans support repeat seeks without downloading the same bytes again.
- Separate authenticated cache representations, ignore cache errors, retain system/VPN transport.
- Connection/read timeouts 15s/20s; no TLS validation bypass or forced direct networking.
- Flutter caller uses native request headers, no extra Dart localhost proxy.

App-specific buffer tuning is in audio_player_service.dart. This is a streaming
cache, not an entry in the user's downloaded works library. Android can evict it.
