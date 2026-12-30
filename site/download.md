---
title: Download Wolfmux Map for Mac
description: Install Wolfmux Map on your Mac with Homebrew or a disk image, check the download, update it, and open it the first time when macOS blocks it.
---
# Download Wolfmux Map for Mac

Wolfmux Map @VERSION@ needs macOS Sonoma (14) or later and Apple's Command Line Tools. It supports Apple silicon and Intel Macs.

[Install or update Wolfmux](/wiki/installation/) before you open the app. Wolfmux @VERSION@ is the matching release. If macOS asks you to install the developer tools, follow the prompt, then reopen Wolfmux Map.

## Install with Homebrew

```bash
brew install --cask ammarfarooqi/wolfmux/wolfmux-map
```

Then open Wolfmux Map from Applications. To update later, run `brew upgrade --cask ammarfarooqi/wolfmux/wolfmux-map`.

## Download the disk image

1. [Download Wolfmux Map @VERSION@ (.dmg)](https://github.com/ammarfarooqi/wolfmux/releases/download/v@VERSION@/Wolfmux-Map-@VERSION@.dmg).
2. Open the disk image, drag **Wolfmux Map** into **Applications**, and eject the disk image.
3. Open Wolfmux Map from Applications.

To check the download, run `shasum -a 256` on the disk image in Terminal. The result must match this SHA-256:

```text
@SHA256@
```

If it differs, do not open the disk image. Download a fresh copy and check again. If it still differs, [tell us on GitHub](https://github.com/ammarfarooqi/wolfmux/issues).

To update, choose **Check for Updates** in the **Wolfmux Map** menu. If there is a new version, download it from this page, quit the app, drag the new copy into Applications and choose **Replace**.

## The first time you open the app

The app is not notarized by Apple, so macOS warns you and may refuse to open it. If you trust the download:

1. Try to open Wolfmux Map once, then close the warning.
2. Open **System Settings**, then **Privacy & Security**, and scroll down to **Security**.
3. Click **Open Anyway** next to Wolfmux Map, then confirm with your password or Touch ID.

macOS may ask again after an update. See [Apple's instructions](https://support.apple.com/en-us/102445). You can also use the Map without the app: run `teamctl map`.
