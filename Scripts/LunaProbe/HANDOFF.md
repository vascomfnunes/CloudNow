# Amazon Luna on Apple TV — agent handoff

**18 December 2026 · Amazon Luna is integrated into `CloudNow` and verified end-to-end on a physical Apple TV 4K (`AppleTV14,1`, tvOS 26).** `Scripts/LunaProbe/` is kept intact as a standalone fallback app. The `CloudNow` integration lives in [CloudNow/Luna](../../CloudNow/Luna) and wires `.amazonLuna` into the service picker and provider switcher while sharing `CloudRTCRuntime.peerConnectionFactory` and `CloudAudioSessionCoordinator`.

## Preserve the working copy

At handoff the checkout was on `main` at `9483d64`. The entire `Scripts/LunaProbe/` directory was **untracked**. A fresh clone of that commit will lack the prototype. Check `git status --short --untracked-files=all Scripts/LunaProbe` before switching worktrees. Transfer the complete source directory, including the Xcode project and JavaScript resources, if moving to another machine. No temporary Chrome profile, build cache or previous chat is required.

The user maintains a personal sideloaded fork and accepts private tvOS WebKit. App Store distribution is outside the project goal. Private WebKit usage stays confined to `CloudNow/Luna/` (and this standalone fallback under `Scripts/LunaProbe/`).

## Reproduce the baseline

Run from the repository root on an Apple Silicon Mac with Xcode, a tvOS simulator runtime and Node. The first build needs network access for the pinned LiveKitWebRTC package. The last successful run used the arm64 Apple TV 4K simulator at 1080p on tvOS 27.3.

```sh
node Scripts/LunaProbe/test.mjs
node Scripts/LunaProbe/TV/test.mjs
swift test --package-path Scripts/LunaProbe/Swift
open Scripts/LunaProbe/TV/LunaProbe.xcodeproj
```

Select the **LunaProbe** scheme and an Apple TV simulator. In **Edit Scheme → Run → Arguments**, use these configurations in order. Filter Xcode’s console for `LunaProbe`.

| Launch arguments | What to verify |
| --- | --- |
| None | The app displays colour bars and reports Passed. Two JavaScript peers exchange binary and text echoes over separate channels, decode at least 30 synthetic 1080p frames and close. |
| `--luna-page --check-offer` | The signed-out page renders and the status reports Native offer verified and Peer closed. The injected test checks H.264, Opus and SCTP locally. It never submits the offer to Amazon. |
| `--luna-page` | Use this for interactive work. The page loads with the bridge available. The last run showed a cookie notice and Sign In. |

If the simulator returns to Home after relaunch, foreground the existing process. During testing the app was suspended and resumed with its page intact. For a device compile without signing, run

```sh
xcodebuild -project Scripts/LunaProbe/TV/LunaProbe.xcodeproj \
  -scheme LunaProbe -configuration Debug -destination 'generic/platform=tvOS' \
  CODE_SIGNING_ALLOWED=NO build
```

That build passed. Physical Apple TV execution is untested. For sideloading, set a signing team and a unique bundle ID in Xcode.

## Implementation map

| Area | Files and current behaviour |
| --- | --- |
| TV shell | [Probe.swift](TV/App/Probe.swift) switches between the local test and Luna, exposes native `Back`, `Reload` and mode-toggle buttons, displays the active host (never full URLs) and focus hint, and routes `preferredFocusEnvironments` between the header controls and the web surface. [WebSurface.m](TV/App/WebSurface.m) loads WebKit dynamically, installs the bridge script at document start, checks the frame and security origin, makes the surface focusable on tvOS, traps focus until the user presses Up at the top edge or Menu with no history, and forwards clickpad/swipe/Menu events. |
| Navigation | [Nav.js](TV/App/Nav.js) implements one-way DOM spatial navigation, nested-control deduplication, modal/dialog scoping, inner-container scrolling and a fixed overlay focus ring. It is loaded on demand by [WebSurface.m](TV/App/WebSurface.m) on explicit remote actions and stays completely isolated from `RTCPeerConnection` and `webkit.messageHandlers`. |
| Browser API | [Bridge.js](TV/App/Bridge.js) implements a subset of WebRTC and the gamepad interface. [PageBridge.swift](TV/App/PageBridge.swift) routes commands by document and peer, rejects stale replies and releases peers on navigation. |
| Media | [NativePeer.swift](TV/App/NativePeer.swift) handles SDP, ICE, receive-only transceivers, in-band channels and selected stats. [VideoOutput.swift](TV/App/VideoOutput.swift) renders decoded pixel buffers on one native layer. DOM media tracks and codec selection are incomplete. |
| Input | [Gamepad.swift](TV/App/Gamepad.swift) maps one extended controller. [TV/test.mjs](TV/test.mjs) checks synthetic events, origin filtering and lifecycle. Physical controller delivery to a Luna game remains unverified. |

The working approach delegates account login, catalogue and game provisioning to Luna’s own web application. The separate [Amazon identity CLI](Swift/Sources/AmazonDeviceLogin/) verified an account ID on macOS. Its profile grant provides no demonstrated Luna playback permission. Repeating that login will not sign the WebKit view in.

[Investigation notes](README.md) cover the Chrome measurements, alternate clients and previous experiments. Regular Google Chrome played a game at 1080p60 with H.264 and Opus. Chromium stalled even with the extension removed. Use Chrome as the comparison when diagnosing a failed launch. The [Luna ATV reference](https://github.com/Joshlucpoll/luna-atv/tree/d67de3f81c493346dcc52ebe7877894262a18837) had no repository licence at the reviewed revision. The probe was implemented independently.

## Next steps in order

1. **Remote navigation (done).** Inspection of `WKWebView` on tvOS 27.3 showed zero natively focusable subviews. `WebSurface` is now focusable with a teal border, a fixed overlay focus ring ([Nav.js](TV/App/Nav.js)), clickpad (`UIPress`) and swipe support, carousel row container skipping, `position: fixed` modal scoping + `MutationObserver` re-focusing, and native `Quit to Luna` / `Back` / `Reload` buttons in [Probe.swift](TV/App/Probe.swift).
2. **Interactive sign-in (done).** Private `WKWebView` on tvOS does not activate `inputManagerState` for JS-focused inputs. Selecting a text field now opens a native tvOS `UIAlertController` with a `UITextField` (`isSecureTextEntry` for passwords, appropriate `keyboardType`, no logging of values, and never reading `el.value`), writing back via the native value setter plus `input`/`change` events. Sign-in, return to the catalogue, and session persistence across relaunches were verified on both simulator and physical Apple TV. Sign-in pages remain outside the RTC bridge.
3. **First live launch (done).** Setting `customUserAgent` to `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15` (leaving `navigator.platform` and `maxTouchPoints` intact) plus `navigator.standalone = true` and `matchMedia('(display-mode: standalone)')` passes Luna’s browser and PWA checks. Added `INFOPLIST_KEY_NSMicrophoneUsageDescription` and `INFOPLIST_KEY_NSLocalNetworkUsageDescription` to [Build.xcconfig](TV/Build.xcconfig) for physical Apple TV. Configured `LKRTCAudioSessionConfiguration` / `AVAudioSession` to `.playback` / `.default`. Expanded `video.layer` to full screen (`view.bounds`, black background) and subclassed `GCEventViewController` (`controllerUserInteractionEnabled = false` while streaming). Verified live full-screen video, audio, and 125 Hz data-channel traffic on both simulator and physical `AppleTV14,1`.
4. **Real input and lifecycle (done in probe, verified in CloudNow).** Added real controller `vendorName` ID, snapshot copies in `navigator.getGamepads()`, `gamepadconnected` re-dispatch on stream connect, `Luna Menu` (hides video layer and holds `Escape` for 1.6 s to open Luna’s in-game overlay so **Exit Game** ends the server session cleanly), `Disconnect` (closes local peer and returns home), and auto-refocus to the web surface after `Back`/`Reload`/`Disconnect`. Modal buttons below narrow cards (`Cancel` / `Switch to this device`) are selectable via full-viewport scoping and leaf `[tabindex="-1"]` handling. Note: `Disconnect` drops only the local peer; Amazon’s server may hold the session briefly unless exited via Luna’s overlay.
5. **CloudNow integration (done).** Added `.amazonLuna` to [CloudGamingProvider.swift](../../CloudNow/Services/CloudGamingProvider.swift), [CloudServiceSelectionView.swift](../../CloudNow/UI/CloudServiceSelectionView.swift), [CloudNowApp.swift](../../CloudNow/CloudNowApp.swift), [PersistenceStore.swift](../../CloudNow/PersistenceStore.swift), [AppDataManager.swift](../../CloudNow/AppDataManager.swift), and [CloudNow-Bridging-Header.h](../../CloudNow/CloudNow-Bridging-Header.h), with all Luna-specific code isolated in [CloudNow/Luna](../../CloudNow/Luna) (reusing [CloudRTCRuntime.swift](../../CloudNow/Streaming/CloudRTCRuntime.swift) and `CloudAudioSessionCoordinator`). `Scripts/LunaProbe/` remains untouched as a standalone fallback (including its custom app icon). Verified working on physical `AppleTV14,1`.

Preserve the HTTPS main-frame allowlist for `luna.amazon.com` and `luna.amazon.co.uk` in both JavaScript and native code. Test changes against a foreign frame and an old document. Do not expand access to Amazon login pages to work around text entry.

## Before handing off again

Update this file with the last successful milestone, the first failing step and the environment used. Follow [AGENTS.md](../../AGENTS.md), verify both tool versions against [README Linting](../../README.md#linting) and report both results. The repository checks exclude the standalone probe, so rerun its tests and affected Xcode builds separately.

```sh
swiftformat --lint --config .swiftformat CloudNow CloudNowTests CloudNowUITests
swiftlint --strict --config .swiftlint.yml CloudNow CloudNowTests CloudNowUITests
```
