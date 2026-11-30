# Shortcut review fixes implementation plan

> Execute the six reviewed fixes with regression tests first. Preserve existing Chinese copy changes and public shortcut identifiers. No new dependencies or commits are required.

Goal: prevent wrong-account/duplicate or cancelled execution, preserve native output and complete bounded action chains, and isolate dependency initialization.

Architecture: retain the existing extension/request-file/guest bridge. Match exact app and data container, claim requests atomically across processes, and reject expired work at the execution boundary. Prefer public AppIntents accessors over reflecting framework internals.

## Tasks

- [x] Transport: add failing regression cases for different app copies/containers, concurrent claim attempts and expired/cancelled requests. Add target identity to payload and launch URL; validate in scanning and direct callback entry; atomically claim before execution. Always clean caller-owned files on success, failure or cancellation without allowing replay of already claimed work.
- [x] Runtime: add failing tests for computed result properties, multi-hop/cyclic opensIntent, unrelated failing dependencies and required dependencies. Use public result properties; resolve only dependencies declared by each intent; follow existing chained intent instances with an explicit depth limit and meaningful failure.
- [x] Entity serialization: reproduce @Property metadata being returned instead of its value. Read the public wrapped value through the existing AnyIntentValue pattern, preserving optional values, ordinary fields and nested collection behavior.
- [x] Verification: provide a repeatable command running all Swift regressions; run the complete suite, iOS build/typecheck and static analysis. Review the final diff independently.

## Cleanup plan (after regression protection)

1. Delete repeated per-branch request cleanup after introducing a single lifecycle owner.
2. Delete global dependency warmup and its private cache mutation; preserve initialization needed by the selected action.
3. Replace value/dialog/opensIntent and EntityProperty-container reflection with public APIs where available; remove obsolete pass-through helpers and unused depth arguments.
4. Keep only safeguards required by the six fixes. Do not add retry frameworks, dependencies, UI settings, speculative protocols or unrelated rewrites.

## Review focus and functional gaps

Tests must cover same Bundle ID with different folders, same folder with different data containers, process races, cancellation before late notifications, chain limit exhaustion, optional outputs/properties, and dependencies on chained intents. Explicit user account selection, extension-only actions, and runtime candidate/entity selection are assessed as follow-ups, not automatically added features.

## Evidence

- Entity regression: 49 passed / 5 failed before accessor fix, 54 passed / 0 failed after.
- Runtime regression: 17 passed / 7 failed before fixes. Additional custom-result and inherited-dependency regressions were individually observed failing and fixed; final runtime suite has 52 passing assertions.
- Request lifecycle regression: 4 passed / 8 failed before owner cleanup/cancellation handler, 12 passed / 0 failed after.
- Routing regression: old matching/claim algorithm 2 passed / 8 failed; exact scope/container and 12-process atomic claim pass. Additional URL forwarding and scope selection coverage added.
- Ruling: carry explicit app scope through cold launch, existing host UI, guest URL forwarding and multitask extension inputs rather than rejecting same-name shared/private apps. This necessarily touches existing launch interfaces, keeps scope optional for legacy callers, and prevents an identity-safe executor from silently launching the wrong app before rejecting it.
- Ruling: keep only the SDK compatibility reflection for async dependency registrations, custom stored result fields and new type-erased opensIntent. Remove private cache mutation; use public setters/accessors where possible. Arbitrary custom computed dialog/opensIntent is a documented SDK limitation.
- Final regression command: `bash Tests/run-tests.sh` => 143 passed, 0 failed (catalog/arguments/entity 54, runtime 52, lifecycle 12, transport 25). `bash -n Tests/run-tests.sh` and `git diff --check` pass.
- Final unsigned build: `xcodebuild -project LiveContainer.xcodeproj -scheme LaunchAppExtension -configuration Debug -destination generic/platform=iOS -derivedDataPath <fresh temporary directory> CODE_SIGNING_ALLOWED=NO build` => BUILD SUCCEEDED. A clean directory was used for the full build, then final callback-boundary changes were rebuilt successfully.
- `TweakLoader.SwiftFileList` contains both runtime Swift sources; `nm -gU` confirms LCShortcutBridgeDirectRunner, LCShortcutBridgeGuestLogger and LCShortcutBridgeRequestRouter in the built dylib.
- Same Xcode scheme/configuration `analyze` completed with exit 0. Normalized diagnostic path/message comparison with the pre-change analysis shows no additional warnings; pre-existing analyzer/compiler findings remain.
- Independent read-only whole-diff reviewer: APPROVE, no outstanding blocking findings. Custom stored-result fallback and foreground callback consumption were rechecked after regression strengthening.

## Necessary logic and deferred features

Necessary: exact app scope/folder/container identity, atomic cross-process claims, expiration/cancellation checks, bounded chaining of existing instances, and only the SDK compatibility reads that have no public equivalent. Public accessors/setters replace private value/cache mutation.

Removed: global dependency warmup, private cache buffer/lock mutation, guessed EntityProperty container layout, guessed IntentResult value storage, repeated branch cleanup, process-local request sets, obsolete chaining wrapper/depth parameter, and unused Session/request-scanner state. No new dependency or automatic retry framework.

Recommended follow-ups, not added in this fix:
1. Default diagnostic redaction: parameters and injected/output summaries can contain private data; prefer parameter names/types and elapsed time over values.
2. Optional explicit account/data-container selection so changing the app default does not redirect an existing shortcut to another account.
3. Explain unsupported actions at selection time. Metadata currently includes independent PlugIns actions that the executor refuses; clear labeling/exclusion should precede a new extension executor.
4. Known-value entry for primitive parameters with dynamic choices, followed only as needed by entity candidate querying and ID resolution.

Verification limits: macOS regressions compile real production sources and exercise the runtime entry point, actual request files, cancellation and 12 independent consumer processes. They do not execute iOS UIKit/XPC launching, suspended-process wakeups, real external security-scoped containers or multiwindow scheduling. Async AppDependency resolution still relies on read-only system layout; custom computed dialog/opensIntent lacks public protocol getters. Already claimed/started third-party actions cannot have their side effects rolled back.


## Changed files (including preceding Chinese copy edits)

- `LaunchAppExtension/GuestShortcutBackgroundRunner.swift`
- `LaunchAppExtension/GuestShortcutBridge.swift`
- `LaunchAppExtension/GuestShortcutCatalog.swift`
- `LaunchAppExtension/GuestShortcutOptions.swift`
- `LaunchAppExtension/LaunchAppExtension-Bridging-Header.h`
- `LaunchAppExtension/LaunchAppIntent.swift`
- `LaunchAppExtension/PrepareGuestArgumentsIntent.swift`
- `LaunchAppExtension/RunGuestActionIntent.swift`
- `LaunchAppExtension/SetGuestArgumentIntent.swift`
- `LiveContainer/LCBootstrap.m`
- `LiveContainer/LCSharedUtils.h`
- `LiveContainer/LCSharedUtils.m`
- `LiveContainerSwiftUI/App/AppDelegate.swift`
- `LiveContainerSwiftUI/Models/LCAppModel.swift`
- `LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.h`
- `LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m`
- `LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.h`
- `LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m`
- `LiveContainerSwiftUI/MultitaskSupport/MultitaskAppWindow.swift`
- `LiveContainerSwiftUI/Utilities/LCUtils.m`
- `LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift`
- `LiveContainerSwiftUI/Views/AppList/LCAppListView.swift`
- `LiveProcess/main.m`
- `README.md`
- `Tests/GuestShortcutTests.swift`
- `TweakLoader/ShortcutBridge.h`
- `TweakLoader/ShortcutBridge.m`
- `TweakLoader/ShortcutBridgeLogger.swift`
- `TweakLoader/ShortcutBridgeRunner.swift`
- `TweakLoader/UIKit+GuestHooks.m`
- `LaunchAppExtension/GuestShortcutRequestFiles.swift`
- `Tests/GuestShortcutRequestFilesTests.swift`
- `Tests/ShortcutBridgeRuntimeTests.swift`
- `Tests/ShortcutBridgeTransportTests.m`
- `Tests/run-tests.sh`
- `TweakLoader/ShortcutBridgeTransport.h`
