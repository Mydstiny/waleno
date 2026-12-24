# Wallpaper Engine Backend

FastAPI backend — download queue, cache storage, metadata proxy.

## Quick Start (Windows)

```powershell
cd backend
python -m venv venv
.\venv\Scripts\python.exe -m pip install -r requirements.txt
.\venv\Scripts\python.exe run.py --reload
```

## Quick Start (Linux)

```bash
cd backend
python3 -m venv venv
source venv/bin/activate
pip install -r requirements.txt
python run.py --reload
```

## Deploy to your own server (Ubuntu 24.04)

```bash
sudo bash deploy/install.sh
sudo waleno-steam-login
sudo bash deploy/enable-https.sh <domain or public IPv4>
sudo waleno-show-access <domain or public IPv4>
```

Steam only serves Wallpaper Engine items to accounts that own it, so anonymous downloads are refused. `waleno-steam-login` signs in by QR code; no password is typed or stored. Ports 80 and 443 must be open. `deploy/AGENT.md` has the instructions for an AI assistant.

## DepotDownloader Setup

Download from https://github.com/SteamRE/DepotDownloader/releases:

- **Windows**: `DepotDownloader-windows-x64.zip` → extract to `backend/`
- **Linux**: `DepotDownloader-linux-x64.zip` → extract to `backend/`

Or set `WPE_DEPOTDOWNLOADER_PATH` env var to your binary path.

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `WPE_BACKEND_HOST` | `0.0.0.0` | Listen address |
| `WPE_BACKEND_PORT` | `8000` | Listen port |
| `WPE_CACHE_DIR` | `./cache` | Download work directory |
| `WPE_STORAGE_DIR` | `./storage` | Packaged zip output |
| `WPE_CACHE_QUOTA_BYTES` | `42949672960` | Cache quota (40 GB) |
| `WPE_DOWNLOAD_TIMEOUT_SECONDS` | `1200` | Per-task timeout |
| `WPE_MAX_CONCURRENT_DOWNLOADS` | `1` | Max parallel downloads |
| `WPE_MAX_QUEUED_DOWNLOADS` | `32` | Max distinct downloads waiting for a worker |
| `WPE_DOWNLOAD_ENABLED` | `false` | Enables package distribution and download task APIs |
| `WPE_ACCESS_TOKEN` | (empty) | Requires `Authorization: Bearer` on every endpoint except health. The server refuses to listen on a public address without it. |
| `WPE_STEAM_USERNAME` | (empty) | Uses the DepotDownloader session remembered for this account |
| `WPE_ADMIN_TOKEN` | (empty) | Enables report intake and authenticates moderation requests |
| `WPE_MODERATION_DB` | inside the storage directory | Persistent SQLite reports and withdrawals. Keep it with backups. |
| `WPE_STEAM_API_KEY` | (empty) | Steam Web API Key (T-003) |
| `WPE_DEPOTDOWNLOADER_PATH` | `./DepotDownloader` | Binary path |

## API Endpoints

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/api/v1/health` | Health + queue + cache stats |
| `GET` | `/api/v1/config` | Download switch and DepotDownloader availability |
| `POST` | `/api/v1/workshop/download` | Create download task |
| `GET` | `/api/v1/workshop/tasks/{task_id}` | Task status/progress |
| `DELETE` | `/api/v1/workshop/tasks/{task_id}` | Cancel this request. The worker stops after all requesters cancel. |
| `GET`, `HEAD` | `/api/v1/storage/{workshop_id}.zip` | Cached zip download |
| `GET` | `/api/v1/status` | Steam session state, disk space, active downloads (owner only) |
| `GET` | `/api/v1/storage` | Packages kept on the server (owner only) |
| `DELETE` | `/api/v1/storage`, `/api/v1/storage/{workshop_id}.zip` | Remove all or one kept package (owner only) |
| `POST` | `/api/v1/workshop/items/{workshop_id}/reports` | Submit `reason` as `copyright`, `unsafe_content` or `other_policy` |
| `GET` | `/api/v1/admin/workshop/reports` | Review aggregated reports with `X-Admin-Token` |
| `POST` | `/api/v1/admin/workshop/{workshop_id}/withdraw` | Persist withdrawal, stop active download and purge cached ZIP with `X-Admin-Token` |

Owner-only endpoints require `WPE_ACCESS_TOKEN`, or a server that listens on localhost only. `steam_state` reflects the last download: `ready`, `expired`, `unknown` (nothing downloaded since the restart) or `missing`.

Keep the moderation endpoints behind the deployment's existing admin access boundary. Each download request gets a separate ID even when several requests share one worker. New and existing links for withdrawn works return HTTP 410. If a withdrawal response reports `cache_purged=false`, fix the storage error and call the withdrawal endpoint again. Plan a single backend worker for this in-memory download queue.

## Manual DepotDownloader Test

```bash
# Test anonymous Workshop download (Wallpaper Engine = app 431960)
./DepotDownloader -app 431960 -pubfile <public_workshop_id> -dir test_download
```

Expected results:
- **Public item with an available manifest**: downloads wallpaper files to `test_download/`
- **Unavailable/restricted item**: may exit successfully without files; the backend rejects this as `DEPOT_EMPTY` and does not create an empty ready zip
- **No Steam login**: anonymous mode is used; no Steam password, Cookie, Token or proxy secret is supplied

## Task Lifecycle

```
POST /download → queued → downloading → packaging → ready
                                    ↘ failed
                  queued → cancelled
```
