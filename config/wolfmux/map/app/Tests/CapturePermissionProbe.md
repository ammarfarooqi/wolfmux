# Capture permission probe

With the Mac owner's approval, run `bash config/wolfmux/map/app/Tests/check-capture-permissions.sh` from a terminal with neither Screen Recording nor Microphone access. Follow the two prompts in the probe window. The script records the macOS version and prints **OK** or **NOT OK** on the last line. Relay those two lines to the lead.

1. The script signs a separate probe and starts a disposable tmux server from it. The probe and pane must both start without either permission.
2. The probe asks the owner to select a display and drag over an empty area. It discards the image in memory. Both the probe and pane must still report no standing Screen Recording access.
3. The probe asks the owner to grant microphone permission, then quits. The script stops the server and reopens the probe under the same bundle ID. The probe must report microphone access, and its fresh pane must report neither permission. The script samples the pane again after the probe closes.
4. The script starts a fresh disposable server from the terminal and samples a pane there before and after opening the probe. Neither sample may report either permission.
5. The script stops its disposable server, resets only the probe's microphone grant and removes the temporary bundle. A failed or ambiguous check keeps the corresponding Map control off.

The probe signs with Hardened Runtime and the Audio Input entitlement needed for Core Audio. The Map needs the same entitlement when enabling dictation. The production Map currently requests neither permission. [Apple's notes on the content picker](https://developer.apple.com/videos/play/wwdc2023/10053/?time=629) · [Apple's Audio Input entitlement](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.device.audio-input).

Run the check in a desktop session with a harmless area visible. The probe requests microphone permission without opening the microphone or writing audio.
