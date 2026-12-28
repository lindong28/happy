# happy-ios

The native iOS client for Happy: Swift, UIKit and GRDB.
Read [AGENTS.md](AGENTS.md) before changing anything.
It has the rules, the target layout and how to build on Linux (with `swift`
and `xtool`) and on macOS (with XcodeGen and Xcode).

The app requires iOS 26 and Swift 6.2. Home's list and both chats draw on
UltraView's UltraList; see [Home list](docs/HOME-RENDERERS.md) and
[Chat list](docs/CHAT-RENDERERS.md) for the implementation and checks.

```sh
swift test --build-system native   # Linux or macOS: crypto, wire, store, sync, layout
xtool dev build                    # Linux: the dev app bundle, needs `xtool sdk`
xcodegen && open Happy.xcodeproj   # macOS
```

For live phone session checks, use [iPhone session acceptance](docs/DEVICE-ACCEPTANCE.md). It covers target identity, safe input and resuming an interrupted test, with separate fixture and real-device evidence.

## Filter sessions by computer

To find an open question or approval, open the upper-left menu and turn on **Needs your input**. It starts off. Choose **All computers** to include other computers. This filter shows active sessions with a pending request in the latest synced state. Reconnect before relying on an empty list. Turn it off again, or tap **Show other sessions** on the empty screen, to see the rest of the history.

Open the original conversation to answer. A receipt from the CLI confirms it received the answer. Check the next turn and its result to see what actually ran. If the response was refused or there is no confirmation, check that same conversation before trying again. An older CLI may leave an approval unconfirmed until the session updates. A closed form alone does not tell you who closed it or whether the work finished.

In a Happy CLI account, the home screen's upper-left menu chooses **All computers** or a computer's name. This is the only connection selector on home. The choice applies to both the flat and project lists, including their archived sessions. Offline computers remain selectable so their history stays readable. The selected name appears in the header; connection and network status temporarily take its place while reconnecting. The selection lasts while this account's home screen stays open; reopening it starts with All computers.

With a computer selected, tap compose to start there. With All computers selected, compose first asks which computer to use; cancelling leaves the list and draft unchanged. The chat's computer picker still lets you change the destination before sending. Changing computers clears the previously selected folder and worktree, since those paths belong to the previous computer. When the selected computer is unavailable, reconnect it or choose another before starting work.

Computers come from the current account's machine registrations. Pair each additional computer with the **same account and relay server**; it then appears without an app update. Manage and switch accounts in **Settings**: relay connections show their server domain and type, and an unnamed connection is displayed as **My computers**. A connection named after a computer can still be a separate account with a different machine list. Existing accounts, credentials and history are retained when updating the app with the same bundle identity; no server migration is needed for this filter. Happy Agent connections retain their own home and remain accessible from Settings.

## Codex native configuration development

The personal downstream fork adds a read-only view for Happy CLI sessions started with `happy codex --native-config`. The composer reads the model, reasoning effort and permission values published from Codex's resolved thread response. It ignores old composer picks and account defaults for those sessions, and sends prompts without model, effort or permission overrides. Other session modes keep their existing behavior. See the [CLI development status](../happy-cli/README.md#codex-手机接续开发分支验证状态) for the remaining end-to-end checks.

This is development work, not a released iPhone build. Core tests run on macOS with `swift test --build-system native --filter NativeConfigComposerTests`; they do not compile UIKit or prove device behavior. A simulator runtime is required for the Xcode simulator build. Device installation additionally needs a signing team and Developer Mode. Use a separate, developer-owned bundle identity for a personal build so it does not replace the official app.

The paired native mobile CLI also supports rewinding from the desktop's double-Escape history picker within the original chat. `LocalStore` retains the encrypted metadata projection and source messages; `LocalChatFeed` rebuilds the visible history when that projection changes and filters later-arriving older pages through it. Removed turns, their phone inputs and approval cards do not become a separate visible branch. Both the CLI and this iOS consumer must be updated together. `CodexRewindProjectionTests` covers live metadata observation, reopening from local state, late history and outbox/approval overlays, including the production `LocalStore` → `FeedState` path. User text from older CLI builds is matched by the existing thread/item identity; `codexThreadId` must survive the store metadata projection. On 2026-11-18, the Personal build at `7e76bfe` was checked on one iPhone with one MacBook and one test chat after an A→B→A switch across two Codex accounts: it retained the earlier question/answer, removed the final pair after desktop rewind, and kept them hidden after chat reopening and app termination/relaunch. The user separately confirmed no resurrection while reopening offline or after reconnecting. The live backend was still `cf97959`, exercising compatibility with older user messages; the producer fix in CLI `267bce1` has separate regression tests. This does not establish other devices or attachment behavior.

An Apple Personal Team can test on a personal device, but its provisioning expires after seven days; see [Apple's account overview](https://developer.apple.com/help/account/basics/about-your-developer-account/). Apple's [capability table](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) does not provide remote push or Sign in with Apple to free accounts. The `Happy Personal` scheme uses `com.lindong28.happy.personal`, an empty entitlement set and a separate app named Happy Personal. It leaves the upstream variants intact, omits the official `happy` URL scheme, and pairs through its own in-app scanner. It does not register for remote push; its notification settings report Unsupported. Long-term notification delivery remains unverified: the upstream app exchanges APNs tokens through its Expo project, so changing only a bundle identifier does not establish fork notification delivery.

From this directory, generate and build the development variant:

```sh
xcodegen
xcodebuild -project Happy.xcodeproj -scheme 'Happy Personal' \
  -configuration Personal -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build-personal CODE_SIGNING_ALLOWED=NO build
```

The simulator build completed on Xcode 26.6 with the iOS 26.5 runtime. A Personal Team build was also signed, installed and opened on an iPhone 14 running iOS 27.2. That device completed pairing, prompt exchange, native blocking/asynchronous questions, an ask-user MCP form, full local configuration details and session resume after a native Codex CLI round. Reinstalling the updated build preserved its account and conversation. The user also received a model reply over cellular after stopping the previous turn. The same phone created one session in a selected directory on each of a MacBook, Mac Studio and Mac mini, then continued both remote sessions. A pending question on mini survived backgrounding and app termination/relaunch; its submitted answer continued the original conversation. These are development checks on one phone and three Macs; remote notifications remain unverified.

The same device subsequently accepted and rejected one Codex command approval each. MacBook terminal exit and daemon stop made the session inactive; phone resume retained its context. Studio session/daemon stop followed by daemon restart also allowed phone resume into the original thread. The user confirmed another reply in that thread after disabling cellular and Wi-Fi for about 20 seconds, then reconnecting. This covers phone connectivity and process restart, not a computer reboot, system sleep or host network interruption. Native-configuration sessions show `codex resume THREAD_ID` as their terminal fallback; exit that CLI before resuming from the phone. Live phone synchronization while an independent native CLI is running has not been verified.

`Personal` uses release compilation conditions consistently with its Swift packages, while keeping automatic development signing. On-device builds require your own `DEVELOPMENT_TEAM`, a connected trusted iPhone with Developer Mode enabled, and an Apple Account signed into Xcode. Trust your own developer certificate in iPhone Settings if first launch requires it. Other adopters must supply their own `PRODUCT_BUNDLE_IDENTIFIER` as an Xcode build setting. Rebuild and reinstall with the same bundle identity before the development profile expires; installation does not require removing the app or its account. Do not use this development scheme for App Store distribution.

## Production continuation

The native iOS app continues the existing `com.ex3ndr.happy` App Store Connect
listing, following the React Native app's 1.8.0 (154) and the first native
2.0.0 builds (155–157). The next production build is **2026.11.1 (158)**, for
TestFlight. Development and preview keep their separate bundle identities and
share the same version. The version is set once in `project.yml` (see
[Versioning](AGENTS.md#versioning)); production's build number is set in
`App/Info-Production.plist` and the Happy target's Release settings. The
client header reads the bundled version. Keep the existing signing team and
default Keychain access group so the RN credentials and Expo installation ID
survive an in-place upgrade.

Follow [the release skill](../../.agents/skills/release/SKILL.md) from a clean
local `main` matching freshly fetched `origin/main`. Production signs manually
with the distribution certificate and profile and uploads with the App Store
Connect API key: the Xcode account on the release Mac has no access to this
app. App Review submission and public release each need separate user
authorization. An upload gets no tag: report its upload ID and binary
SHA-256. When a build is released publicly on the App Store, tag its exact
source commit `native-ios-<version>-build<build>`; that moves the version
on (see [Versioning](AGENTS.md#versioning)). Never move an existing tag. No
GitHub Release is needed for a native build.

## Native Mac app

`HappyMac` is a genuine **AppKit / macOS SDK** target, not Catalyst,
"Designed for iPad", SwiftUI, or the Tauri client. UIKit and AppKit share
account composition, SQLite, crypto, sync and presentation models through
`HappyClientKit`, while keeping their views separate. Requires macOS 14+
and Xcode 26+ (Swift 6.2). This is a functional relay-client port, not yet
full mobile feature parity.
See [Mac build and behavior](docs/MAC.md) for building, testing and limitations.

```sh
xcodegen
xcodebuild -project Happy.xcodeproj -scheme 'Happy Mac' \
  -destination 'platform=macOS' \
  -derivedDataPath .build-mac build
open .build-mac/Build/Products/Debug/HappyMac.app
```

The chat fixtures (`Sources/HappyUI/Chat/Fixtures`) are built in Debug and
where `HAPPY_FIXTURES` is set, never in the shipped app. The hosted tests use
them, so to run those in Preview:

```sh
xcodebuild test -scheme HappyUIKitHosted -configuration Preview ENABLE_TESTABILITY=YES \
  "SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) HAPPY_FIXTURES" ...
```
