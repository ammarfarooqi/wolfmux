# Download Wolfmux Map for Mac

Wolfmux Map @VERSION@ requires macOS Sonoma 14 or later and Apple’s Command Line Tools. Use Wolfmux @VERSION@ with this build. Other Wolfmux versions work if they support the same Map interface. @ARCHITECTURE_COPY@

[Install or update Wolfmux](https://github.com/ammarfarooqi/wolfmux#readme) before opening the app. If macOS prompts you to install the developer tools, follow the prompt, then reopen Wolfmux Map. If Wolfmux Map says it could not start and needs the tools, [follow Apple’s installation instructions](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools).

## Install with Homebrew

Run this in Terminal, then open Wolfmux Map from Applications.

```sh
brew install --cask ammarfarooqi/wolfmux/wolfmux-map
```

Homebrew checks the download against the checksum in the cask. To update, run `brew upgrade --cask ammarfarooqi/wolfmux/wolfmux-map`.

## Download the disk image

[Download Wolfmux Map @VERSION@ (.dmg)](https://github.com/ammarfarooqi/wolfmux/releases/download/v@VERSION@/Wolfmux-Map-@VERSION@.dmg)

SHA-256 `@SHA256@`

To verify the download, type `shasum -a 256 ` in Terminal with a space at the end, drag the downloaded disk image into the Terminal window, then press Return. The first string in the output must match the SHA-256 above. If it differs, do not open the disk image. Download a fresh copy from this page and check again. If the checksum still differs, do not install it and [tell us on GitHub](https://github.com/ammarfarooqi/wolfmux/issues).

Open the disk image, drag Wolfmux Map into Applications, and eject the disk image. Then open Wolfmux Map from Applications.

To update, choose **Wolfmux Map** → **Check for Updates**. If a version is available, choose **Open Download Page** and download the new disk image. Quit Wolfmux Map, drag the new copy into Applications, choose **Replace**, and open the new copy. You can turn checks off in the Wolfmux Map menu.

## If macOS blocks Wolfmux Map

This build has not been checked by Apple. macOS may block it the first time you open it and may ask you to approve a new version after an update.

If you trust the download, dismiss the alert after trying to open Wolfmux Map. Open **Apple menu** → **System Settings** → **Privacy & Security**. Scroll to **Security**, find Wolfmux Map and click **Open Anyway**. Confirm that you want to open the app and authenticate if macOS asks. [Apple’s instructions for opening an unnotarized app](https://support.apple.com/en-us/102445)
