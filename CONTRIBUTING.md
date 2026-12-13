# Contributing

Thanks for looking at Swoop's insides. A few things that will save you time.

## Build and run

See the README's [Building](README.md#building) section. Use the Debug configuration while developing: it produces "Swoop Dev" with its own bundle identifier and sandbox container, so the release build you use every day is untouched.

## Verify before you open a PR

1. `Swoop/e2e/headless/run-headless.sh` must end with `== ALL PROBES PASS ==`. The probes are compiled with plain `swiftc`, so an Xcode build succeeding does not mean the probes compile — run the script.
2. If you touched anything visual, render the relevant `Swoop/e2e/render-*.swift` script in both light and dark appearance and compare against the same script run on `main`. Most scripts' header comments say what it covers and what it cannot show (off-screen rendering cannot show real glass, for example).
3. If you changed the shelf's frame, size, or position: re-check drop coverage. The panel is a drop target you cannot see while dragging; real drops cluster near its edges. Log some real drags (`~/Library/Containers/app.useswoop.swoop.dev/Data/Library/Logs/swoop.log` records drop coordinates) and confirm none of them fall outside the new frame. Screenshots and probes do not catch this class of regression.
4. New assertions must fail when the code they test is broken. Break the code on purpose once and watch the assertion go red before you trust it.

## Things that look like bugs but are decisions

- The shelf lives on the primary display only.
- Sizes scale up on larger displays and never below the values tuned on a laptop display.
- Text drags are answered with `.copy` only, never `.generic`, so source editors do not cut the selection.
- The panel never orders out when hidden; it parks off-screen at alpha 0. Re-joining a Space during a drag was a 30% failure.

The reason for each is in a comment next to the code. If you change one, change the comment too.

## Style

Swift 5, AppKit for the window and drag plumbing, SwiftUI for content. No third-party dependencies beyond KeyboardShortcuts. Comments explain *why*, especially for any number. No new permissions or entitlements without discussion — "no Accessibility, no network" is a feature.
