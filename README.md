# timbo-utils

Personal macOS menu bar utilities — full Swift source code + Homebrew Casks in one repo.

## Install on any MacBook

```bash
brew tap timBoML/timbo-utils https://github.com/timBoML/timbo-utils
brew install --cask luma micguard
```

Update anytime:

```bash
brew update && brew upgrade --cask
```

---

## Apps

### Luma — Display Brightness Controller
Menu bar brightness control for built-in and external (DDC) monitors, with brightness lock, Apple Night Shift, quick presets, and software Extra Dim.

- **Source:** [`apps/Luma/`](apps/Luma/)
- **Install:** `brew install --cask luma`

![Luma Preview](docs/luma-preview.png)

---

### BluetoothMicGuard — Bluetooth Hi-Fi Mode Guard
Keeps Bluetooth headphones (Bose, AirPods, Sony, etc.) locked in high-quality stereo **A2DP** mode by blocking macOS from hijacking the Bluetooth mic, with a 1-click toggle to **Call Mode** when you actually want the headset mic.

- **Source:** [`apps/BluetoothMicGuard/`](apps/BluetoothMicGuard/)
- **Install:** `brew install --cask micguard`

![BluetoothMicGuard Preview](docs/micguard-preview.png)

---

## Publish a New App or Version

1. Add your source code under `apps/<AppName>/`.
2. Build your `.app` bundle (e.g. `./apps/BluetoothMicGuard/build.sh` or `./apps/Luma/build.sh`).
3. Package and publish:

```bash
./scripts/publish-app.sh /Applications/MyNewApp.app 1.0.0 "Short description"
```

Pass an optional 4th argument for a custom cask name (e.g. `micguard` for `BluetoothMicGuard.app`). The script zips the `.app`, computes its SHA-256, updates `Casks/<token>.rb`, commits, and pushes.
