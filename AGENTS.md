# Agent Guidelines for timbo-utils

## On Every App Update

Whenever you modify or add features to any app in `apps/`:

1. **Update screenshots:** Regenerate and update the app's preview image in `docs/` (e.g. `docs/luma-preview.png`, `docs/micguard-preview.png`) so it accurately reflects the latest UI and features.
2. **Update documentation:** Update `README.md` (and any relevant app docs or cask descriptions) to reflect new features, settings, or behavior changes.
3. **Version & release packaging (when publishing):**
   - Bump `CFBundleShortVersionString` / `CFBundleVersion` in the app's `Info.plist` (if present).
   - Rebuild the `.app` bundle via `apps/<AppName>/build.sh`.
   - Package the new zip into `artifacts/<AppName>-<version>.zip` and update `Casks/<token>.rb` (version + SHA-256).
   - Remove temporary `apps/<AppName>/<AppName>.app` build output before committing so raw `.app` bundles are not tracked in git.
