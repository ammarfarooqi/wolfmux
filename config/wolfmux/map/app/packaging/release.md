# Staging a Wolfmux Map release

Run this on macOS with Apple’s Command Line Tools. Start from a fresh Wolfmux checkout at the commit tagged `v` plus `WOLFMUX_VERSION` from `config/wolfmux/lib/common.sh`. The checkout must be clean, including ignored files. Wait for the installed-backend release build to land in that commit.

```sh
bash config/wolfmux/map/app/release.sh "/path/outside/checkout/new-output-directory"
```

The script builds the release app and stages `Wolfmux-Map-<version>.dmg`, its `.sha256` file, `wolfmux-map.rb`, and `version.txt`. Prefer a single universal app for Intel and Apple silicon. The script mounts the finished image read-only and verifies the app’s signature, including the `dev.wolfmux.map` signing identifier on every architecture. If the app is arm64 only, the generated cask restricts installation to Apple silicon. The output path must be a new directory.

Use `download-page.md` for the site. Fill `@VERSION@` from `version.txt` and `@SHA256@` from the `.sha256` file. The staging command prints the app architecture. For `@ARCHITECTURE_COPY@`, use “This build supports Apple silicon and Intel Macs.” if universal, or “This build requires an Apple silicon Mac.” if arm64 only. The first-open steps in the draft are from Apple’s documentation and await the clean-account test.

## Steps for the authorized publisher

1. Verify that two-factor authentication is enabled on the publishing GitHub account. Review tokens with write access and keep only the ones needed. Enable immutable releases if the repository offers that setting.
2. Verify on GitHub that the pushed release tag points to the exact commit printed by the staging script. The script checks the local tag. Upload the staged DMG and checksum file to the GitHub release for that tag. The generated cask and the site link point to that exact DMG.
3. Download the published DMG again and run `shasum -a 256 -c Wolfmux-Map-<version>.dmg.sha256` from the directory containing the fresh DMG and the staged checksum file. Stop if the checksum differs. Keep published assets immutable and release any fix under a new version.
4. Put the generated `wolfmux-map.rb` in the existing Homebrew tap and put the page and `version.txt` at the site’s `/download/` route. Release the cask and page together once the asset checksum is verified. The app checks `version.txt` on request.
