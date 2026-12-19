# Luna transport experiment

Start with the [agent handoff](HANDOFF.md) for current tvOS status, reproduction steps and the next task.

Use this unpacked Chromium extension on macOS to check the browser side of a
Luna session before implementing a tvOS provider. Run from the repo root.

```sh
node Scripts/LunaProbe/test.mjs
profile=$(mktemp -d /private/tmp/cloudnow-profile.XXXXXX)
echo "$profile"
/Applications/Chromium.app/Contents/MacOS/Chromium \
  --user-data-dir="$profile" --no-first-run --no-default-browser-check \
  --load-extension="$PWD/Scripts/LunaProbe" --enable-logging=stderr \
  https://luna.amazon.com/ 2>&1 | grep --line-buffered 'CloudNowLuna '
```

Check for the ready event. Sign in on Amazon, select an included game and
wait through the queue. Leave the game idle for ten seconds, then play with
a paired controller for ten seconds. Quit the isolated browser and discard
its temporary profile afterwards. It can retain sign-in cookies.

The extension observes new page WebRTC connections and samples getStats()
every three seconds. It sends nothing over the network. Avoid sharing raw
browser logs. Compare the probe’s timing, media and channel reports.

- A new peer with connecting channels can occur during queuing.
- Look for increasing decoded frames and received audio samples on a
  connected peer. Compare codecs with CloudVideoDecoderFactory and the
  LiveKit defaults in CloudRTCRuntime.
- Increasing channel counts show traffic. They cannot identify controller
  messages or establish their format.
- Missing reports are inconclusive for other origins, workers or other
  transports. Repeat without the extension if playback fails.

The browser owns sign-in, library access, launch and signaling. An independent
client still needs Luna authorization, entitlements and a session negotiation
interface. Amazon's generic TV login alone does not demonstrate that access.

## Initial observations

Two launches in the same Chromium profile each created a peer that remained
in the new state with two connecting data channels and no inbound RTP
reported during observation. This does not establish the cause of the stall.
The installed Chromium advertised H.264, H.265, VP8, VP9 and AV1 in a separate
capability check. No negotiated codec was observed.

The probe now also reports signaling and ICE states and local/remote description
types, without recording SDP. Reload the unpacked extension and then the Luna
page to pick up edits. If no remote description appears, investigate session
setup before spending time on video decoding.

## Google Chrome playback confirmed on 2026-12-18

Google Chrome 159.0.8154.113 loaded a game in a temporary macOS profile
with probe.js injected before page load through Chrome DevTools Protocol.
WebRTC and ICE connected. Signaling was stable. Chrome decoded H.264 at
1920 × 1080 around 60 fps and received Opus audio. Over nine seconds,
decoded frames rose from 1,583 to 2,123 and audio samples from 1,308,000
to 1,739,040. This confirms browser playback. Native tvOS remains untested.

Both data channels were open. Their sent/received message counts stayed
at 380/168 and 11/12 over that interval. No controller was connected during that run.

Chromium stalled even without the extension. With the probe, it received
a remote answer but ICE remained new. The cause is unknown.

## Controller run and launch timing

With a controller connected, channel ID 1 (unordered, zero retransmissions)
sent about 125 messages per second during play. Channel ID 3 (ordered,
reliable) sent 15 messages in total by the final check, compared with
14,260 on ID 1. This suggests ID 1 carries input. The message contents
and the role of ID 3 remain unknown. Channel IDs may change between runs.
Chrome reported H.264 profile-level-id 42e01f, packetization mode 1 and
stereo Opus at 48 kHz with in-band FEC enabled.

The probe classifies fetch and XHR resource paths locally by substring.
It reports only matching predefined categories and relative start times
and durations in milliseconds. It omits URLs, headers and bodies. Timing
categories are hints and can miss requests or match unrelated paths.
A signed-in home page already showed login, getpage and session before
any launch. Compare a fresh launch against this baseline, including when
the peer appears, receives an answer and starts receiving media.

[Login with Amazon profile scopes](https://developer.amazon.com/docs/login-with-amazon/customer-profile.html)
cover identity. The [Luna developer overview](https://developer.amazon.com/luna)
does not document how an independent client obtains game entitlements
or negotiates a stream. Before implementing a Swift provider, establish
which client registration, permissions and session lifecycle Amazon supports.
CloudNow separates these concerns in XboxAuthManager, XboxCloudCatalogClient
and XboxCloudSessionAPI. Keep browser credentials out of the prototype.

## Launch from an existing Chrome sign-in

On 2026-12-18, the probe observed the following events relative to peer
creation. The probe sampled WebRTC every three seconds, so media may
have arrived earlier than the first positive sample.

| Elapsed | Observation |
| --- | --- |
| 0 s | Chrome created the peer |
| 0.7 s and 2.8 s | Two requests classified as session completed |
| 3 s | Local offer present, ICE still new |
| 4.7 s | A third request classified as session completed |
| 6 s | Remote answer present, ICE connected, both channels open, six video frames decoded |
| 9 s | Opus samples received and H.264 decoding at 1080p60 |

The user was already signed in. This run did not exercise first sign-in.
The timing alone cannot identify the request carrying the answer or
distinguish provisioning from polling. A session match also occurred
on the idle home page.

## Native client access

Amazon's [TV device registration guide](https://developer.amazon.com/docs/login-with-amazon/register-other-platforms-cbl-docs.html)
describes creating a device client under TVs and Other Devices Settings
in a Login with Amazon security profile. On 2026-12-18 the developer ran the
Swift command on macOS with a registered TV device client. Amazon accepted
the code, and the profile request returned a nonempty account identifier.
The tool discarded the tokens. The test did not run on Apple TV or call Luna.

The [device code request](https://developer.amazon.com/docs/login-with-amazon/retrieve-code-other-platforms-cbl-docs.html)
lists only `profile`, `profile:user_id` and `postal_code`. None describes
a Luna entitlement. We found no documented exchange from a profile token
to a Luna session. [OAuth refresh](https://www.rfc-editor.org/rfc/rfc6749.html#section-6)
cannot expand the original grant. Repeating the identity test or retaining
a refresh token will not resolve Luna access.

Two public projects illustrate the gap. [Luna TV](https://github.com/SpacemanSpiff7/luna-tv/blob/main/README.md)
keeps login and playback inside a WebView. The [C++ Luna client example](https://gist.github.com/MaxNiftyNine/e7df1530c6cfe007a133748d7412092d)
depends on an existing browser session. Neither demonstrates independent
tvOS authorization. Do not put browser session exports in CloudNow.

The next live test is a read-only lookup of a known playable
title with a grant issued to CloudNow. Verify that access ends on
revocation before testing launch and teardown. This requires the
client registration and entitlement interface for Luna.

### What the C++ example establishes

This is a source review of [MaxNiftyNine’s main.cpp](https://gist.github.com/MaxNiftyNine/e7df1530c6cfe007a133748d7412092d).
We did not run the example or import browser data.

| Stage | C++ example | Implication for CloudNow |
| --- | --- | --- |
| Account sign-in | Assumes a browser session and captured request templates. No independent sign-in or account renewal appears in the example. | Keep this separate from per-game authorization. Expired account access must return to sign-in. |
| Play permission | Requests fresh permission for a particular game using the existing session. | A successful profile lookup alone cannot establish playability. Test a known entitled game and a denied title separately. |
| Provisioning | Creates a native offer, requests a server and polls for up to 90 seconds before applying the answer. | Follow the separation of creation, polling and signaling in CloudNow/Xbox/XboxCloudSessionAPI.swift. The timeout is the author's choice. |
| Playback | Waits for a decoded frame and handles connection failure. | Track first decoded video separately from ICE connectivity. |
| Input | Uses unordered delivery with zero retransmissions for gamepad state, with an 8 ms target interval. A separate channel carries display configuration. | The 125 Hz target matches Chrome's measured traffic. Channel IDs and message compatibility still need independent verification. |
| Exit | Closes the local peer. No explicit server release or renewal appears in the main loop. | Confirm server cleanup and expiry semantics before implementing retries. |

The example's browser dependency makes the per-game permission step easy
to mistake for account renewal. A useful independent sign-in test starts
with no existing browser session on the TV and ends with the client
obtaining permission for a specific title. The example does not show how
to obtain the initial client grant or renew it after expiry.

### Draft inquiry for [Amazon Developer Support](https://developer.amazon.com/support/cases/new)

Subject — Amazon Luna streaming client access for Apple TV

We are evaluating a native Swift client for tvOS that would let customers
play games they are entitled to through Amazon Luna. Does Amazon offer
a public SDK or partner program for third-party Luna playback clients?

We registered a TVs and Other Devices client and verified the
profile:user_id scope from Swift on macOS. Can this client obtain a
Luna grant through a separate exchange, or is there a dedicated partner SDK? Which client
registration and permissions cover entitlement lookup, session launch
and revocation? Could you direct us to the sandbox and documentation for
session provisioning, WebRTC signaling, controller input and teardown?

## Standalone Swift loopback

From the repository root on macOS 14 or later with Xcode installed, run

```sh
swift run --package-path Scripts/LunaProbe/Swift LunaLoopback
```

SwiftPM downloads CloudNow's pinned LiveKitWebRTC 144.7559.10 on first
build. Two peers exchange SDP in memory with no STUN or TURN servers.
No Luna login, camera, microphone or controller is needed.

The executable checks the answer for H.264 packetization mode 1, Opus
48 kHz and SCTP. The receiving peer checks binary test messages on an
unordered channel with zero retransmissions and an ordered channel
with default reliability. The labels and payloads are local test data.
The sender supplies synthetic grey frames at a nominal 60 Hz. Success
requires at least 30 decoded frames and a reported size of 1920 × 1080.
The default bandwidth estimate produced 640 × 360 here, so the test
sets the sender estimate to 15 Mbps, matching Chrome's starting value.

This checks local video decoding and channel delivery. It does not
measure sustained frame rate, display video, play audio, implement
Luna input messages or connect to Amazon. The source passed an arm64
tvOS 17 SDK type-check. Runtime verification was on macOS only.

## Amazon identity check

Run the offline tests from the repository root with
`swift test --package-path Scripts/LunaProbe/Swift`. For a live test run

```sh
swift run --package-path Scripts/LunaProbe/Swift AmazonDeviceLogin
```

Enter the public device client ID from your own TVs and Other Devices
registration at the prompt. Keep the verification code private and enter
it only on the Amazon page shown in Terminal. To cancel, press Control-C.

The tool requests only `profile:user_id`, follows Amazon's
[device polling flow](https://developer.amazon.com/docs/login-with-amazon/retrieve-token-other-platforms-cbl-docs.html)
and checks for a nonempty identifier in the
[profile response](https://developer.amazon.com/docs/login-with-amazon/customer-profile-other-platforms-cbl-docs.html).
It uses an ephemeral session, refuses redirects and does not print or
save tokens or the account identifier. Exiting does not revoke consent.
Success verifies Amazon identity only. No Luna API is called.

## Private WebKit experiment for tvOS

Open [LunaProbe.xcodeproj](TV/LunaProbe.xcodeproj) in Xcode. Select the
LunaProbe scheme and an arm64 Apple TV simulator. For a personal device,
choose your signing team and a unique bundle identifier. The project uses
the same pinned LiveKitWebRTC release as CloudNow. Private API code lives
only in the standalone target. Runtime support can differ between releases
and between hardware and the simulator.

### Run the bridge tests

1. Launch normally. The bundled page creates two peers through the
   JavaScript API. They negotiate via LiveKit, echo a binary payload on
   an unordered channel with zero retransmissions and text on a reliable
   channel, then stream synthetic H.264 colour bars. Check for visible
   bars and the Passed label. This requires 30 decoded frames at 1920 ×
   1080 and acknowledgements that both peers closed.
2. Select Open Luna or use the Xcode launch argument `--luna-page`.
   The normal status reports whether the bridge is present on the page.
3. For an additional signed-out check, pass both `--luna-page` and
   `--check-offer`. The injected test creates a peer in the page, checks
   its offer for H.264, Opus and SCTP and closes the peer. It does not
   set a local description, submit an offer or start a game.
4. Run `node Scripts/LunaProbe/TV/test.mjs` at the repo root to exercise
   the JavaScript origin filter, stale document handling, controller
   events and peer cleanup without a simulator.

### Implementation and boundaries

Source review of [Luna ATV](https://github.com/Joshlucpoll/luna-atv/tree/d67de3f81c493346dcc52ebe7877894262a18837)
found no repository licence at that revision. This is an independent
implementation. WebSurface loads private WebKit dynamically. Both the
injected script and native message handler restrict remote access to
the main frame of HTTPS luna.amazon.com and luna.amazon.co.uk on the
standard port. Other origins, including Amazon account pages, cannot
issue peer commands. The app uses WebKit's default persistent data store.
Remove the simulator app to clear its local data after account tests.

PageBridge scopes peers and callbacks to a document and resets on
navigation. NativePeer handles receive-only audio and video transceivers,
offer/answer exchange, ICE candidates, in-band channels and selected
statistics. VideoOutput presents decoded CVPixelBuffers in a native layer.
The controller adapter exposes one extended gamepad with the standard
button layout. Synthetic video generation is restricted to the local test.

The JavaScript API is partial. It does not provide complete DOM media
tracks, negotiated data channels or arbitrary codec selection. Video
uses a single native surface. Browser focus, sign-in text entry, live
audio, physical controller behaviour and actual game launch still need
testing. A successful local offer alone does not establish Luna access.

### Verification on 2026-12-18

On the arm64 Apple TV 4K simulator with tvOS 27.3 the local round trips
passed, the colour bars rendered, and the signed-out Luna homepage
rendered with a successful offer check. The unsigned hardware target
compiled. No physical Apple TV or signed-in Luna session was tested.
