# Jellyfin GPU Watchdog

Simple bash watchdog that periodically verifies NVIDIA NVENC hardware encoding inside a Jellyfin Docker container using a short ffmpeg probe. If NVENC fails, it restarts the container and re‑tests. Designed to mitigate a common class of silent failures where the container suddenly loses access to the GPU (known issue in the NVIDIA container stack – e.g. sporadic device disappearance / `CUDA_ERROR_NO_DEVICE` after driver events). Without a watchdog, Jellyfin just keeps running and all subsequent transcodes fall back to software or fail silently, hurting performance.

This service watchdog:
1. Probes NVENC for cuda capability.
2. Detects failures, Automatically restarts the container and verifies recovery.
3. Sends optional Telegram alerts (initial fail, recovery, critical repeated fail).

Outcome: fewer hours of degraded performance and quicker visibility when the driver/runtime stack hiccups.

## Screenshots

### Jellyfin error
![Jellyfin error](images/jellyfin-error-screenshot.png)

### Recovery notification
![Recovery notification](images/telegram-screenshot.png)

## References:
- https://github.com/NVIDIA/nvidia-container-toolkit/issues/48
- https://github.com/NVIDIA/nvidia-docker/issues/1730#issue-1573551271


## Features
- NVENC probe (ffmpeg nullsrc -> h264_nvenc)
- Auto container restart + post‑restart verification
- Optional Telegram notifications (single function, no extra lib)
- Simple `.env` driven config
- Minimal systemd installer (`install.sh`)
- Log file + journal integration; `./install.sh status` tails live log

## How It Works
1. (Optional but recommended) Waits > 2 minutes after boot before first check (let GPU stack settle and service start)
2. Runs: `docker exec <container> <ffmpeg> -init_hw_device cuda=cu:0 -f lavfi -i nullsrc -c:v h264_nvenc -t 1 -f null -`
3. On success → sleep until next interval.
4. On failure → logs + (optional) Telegram alert → restarts container → waits → re-tests.
5. If still failing → critical alert (only sent once until recovery).

## Requirements
- Docker
- Jellyfin (or other) container with NVIDIA runtime & ffmpeg including NVENC
- NVIDIA drivers + `nvidia-container-toolkit` configured
- (Optional) Telegram bot token & chat id for notifications

## Configuration (.env)
Copy `.env.example` to `.env` and adjust. Only set what you need; unspecified values use defaults.
Notes:
- If `ENABLE_TELEGRAM_NOTIFICATION` is false (or unset) notifications are skipped.
- If token or chat id are missing a single log line records the omission; subsequent messages are suppressed.
- This script does not receive any commands from telegram, there is no plan to add this duo safety reasons (script runs as sudo).

## Quick Install
Path MUST NOT contain spaces (installer aborts if it does).

```bash
# 1) Copy example env file (only needed first time)
cp .env.example .env

# 2) Edit .env and adjust any values (container name, intervals, telegram vars...)
nano .env   # or: nano .env

# 3) Run installer (creates/updates systemd service)
sudo ./install.sh install
```

Show status + live tail (Ctrl+C to stop):
```bash
./install.sh status
```

Remove:
```bash
sudo ./install.sh uninstall
```

## Logging
File: `./logs/jellyfin-gpu-watchdog.log` (created automatically) and systemd journal.
`./install.sh status` prints service status, last 20 journal lines, then tails the file (Ctrl+C to exit).


Example:
```sh
Aug 13 20:24:27 italo-server docker-gpu-monitor.sh[1568511]: [AVHWDeviceContext @ 0x59b07694f180] cu->cuInit(0) failed -> CUDA_ERROR_NO_DEVICE: no CUDA-capable device is detected
Aug 13 20:24:27 italo-server docker-gpu-monitor.sh[1568511]: Device creation failed: -542398533.
Aug 13 20:24:27 italo-server docker-gpu-monitor.sh[1568511]: Failed to set value 'cuda=cu:0' for option 'init_hw_device': Generic error in an external library
Aug 13 20:24:27 italo-server docker-gpu-monitor.sh[1568511]: Error parsing global options: Generic error in an external library
Aug 13 20:24:27 italo-server docker-gpu-monitor.sh[1568514]: 2025-08-13 20:24:27 | 🔁 Restarting container 'jellyfin'...
Aug 13 20:24:29 italo-server docker-gpu-monitor.sh[1568517]: jellyfin
Aug 13 20:24:29 italo-server docker-gpu-monitor.sh[1568789]: 2025-08-13 20:24:29 | ⏳ Waiting 2 minutes before re-check...
Aug 13 20:26:29 italo-server docker-gpu-monitor.sh[1569620]: 2025-08-13 20:26:29 | 🔄 Rechecking GPU NVENC after restart...
Aug 13 20:26:30 italo-server docker-gpu-monitor.sh[1569707]: 2025-08-13 20:26:30 | ✅ GPU NVENC is now working after container restart.
Aug 13 20:26:30 italo-server docker-gpu-monitor.sh[1569710]: 2025-08-13 20:26:30 | 💤 Sleeping for 30 minutes...
italo@italo-server:~/Documents/worldOfText/Linkedin/Content ideas/docker-gpu-monitor$ 
```


## Configuration Changes
Edit `.env` then restart the service:
```bash
sudo systemctl restart jellyfin-gpu-watchdog.service
```

## Troubleshooting
- Path with spaces: move directory (installer refuses such paths, SYSTEMD limitation).
- Permission denied to Docker: run as root (service runs as root by design), double check container name and ensure Docker accessible.
- Immediate NVENC failures: confirm `docker exec jellyfin /usr/lib/jellyfin-ffmpeg/ffmpeg -encoders | grep nvenc` shows nvenc encoders.
- Continuous failures after restart: check `nvidia-smi`, container run args (`--gpus all`), NVIDIA driver stack, and ffmpeg path.
- Telegram not sending: check for one-time log line about missing token/chat id or API error entries.

## License
MIT (feel free to adapt).