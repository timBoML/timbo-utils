# timbo-utils

Personal vibecoded macOS utility apps — source code + Homebrew Casks in a single repo so you can install and update everything on any MacBook in one command.

## Install on any MacBook

```bash
brew tap timBoML/timbo-utils https://github.com/timBoML/timbo-utils
brew install --cask luma micguard
```

Update anytime:

```bash
brew update && brew upgrade --cask
```

## Included Apps

| Cask | App | Source | Description |
| --- | --- | --- | --- |
| `luma` | `Luma.app` | *(pre-built artifact)* | Menu bar display brightness controller |
| `micguard` | `BluetoothMicGuard.app` | `apps/BluetoothMicGuard/` | Menu bar toggle that keeps Bluetooth headphones in Hi-Fi A2DP mode |

## Publish a New App (or New Version)

1. Put the source code in `apps/<AppName>/` (optional, for backup).
2. Build your `.app` (e.g. `./apps/BluetoothMicGuard/build.sh`), then publish it:

```bash
./scripts/publish-app.sh /Applications/MyNewApp.app 1.0.0 "Short description"
```

Optionally pass a custom cask name as the 4th argument (e.g. `micguard` for `BluetoothMicGuard.app`). The script zips the `.app`, computes SHA-256, updates `Casks/<token>.rb`, commits, and pushes to GitHub.
