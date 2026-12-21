# Glide on the real Mac

This optional command checks the focused Google Chrome page on Apple silicon macOS 14 or later. The operator must explicitly request the live Mac and approve the public destination. It uses the existing browser session. No VM, browser extension, remote debugging, model connection, account export or background job is needed.

Build from the root of this fork with the Xcode command-line tools. Precheck runs synthetic tests without opening the browser.

```sh
scripts/precheck.sh
mkdir -p build
swiftc -swift-version 5 -target arm64-apple-macosx14.0 mac/Policy.swift mac/GlideChrome.swift -o build/glide-chrome
build/glide-chrome https://example.org/ --title 'Example Domain'
```

The default checks only the page in front. With explicit authorization, put `--activate` before the URL to bring the running Chrome application forward once without switching tabs or navigating. It can surface another window or profile. Use only when the user expects Chrome to take focus. It cannot be combined with `--open`. To open the requested public page once in the already running signed Chrome application, put `--open` before the URL. Opening activates Chrome, may bring another profile to the front, and can create history entries or trigger website effects. Choose the intended profile first. Launch Services cannot atomically pin a running process during an app update or quit. The command checks its return and never retries or closes a tab. If a page is already open, use the default. All arguments are visible to local process listings. Never supply private URLs, account names, tokens or confidential titles.

Only use explicitly requested safe HTTPS destinations. URL syntax checks cannot prove where DNS resolves or what redirects and page scripts will do. No controls, clicks, forms, transactions, account actions or sign-in are supported. Stop for prompts and takeovers. The user handles sign-in privately while Glide is off. Never change macOS privacy settings or Chrome flags to run a check.

## Evidence and limits

VIEWED (exit 0) means the focused Chrome window and one web root matched twice, 350 ms apart. The AXURL must equal the supplied URL, AXDocument must agree when present, and both the document title and window title must match the supplied landmark with only known browser suffixes and a bounded optional Chrome profile label allowed. These are accessibility signals from one browser. They cannot prove authentication, profile identity, rendering, server behavior or game functionality. No page body, tab history or form fields are read.

A nonzero result is inconclusive. CHROME_RELAUNCH_REQUIRED means macOS reports a mismatch between the running browser and the application on disk. Let the user finish work and relaunch the browser. Never kill it. Missing Accessibility, unavailable web roots, modal windows, redirects, multiple roots or mismatched titles block the check. A watchdog also bounds execution if the system stops responding.

This is a separate Swift entry point in the Glide fork. It uses the bounded accessibility traversal pattern of Glide's PerceptionAXReader and PerceptionAXSupport. It omits the normal AX preparation writes and stops at each web root. It avoids linking the desktop app, FluidAudio, model clients, screen capture and the action executor. The original app and package manifests are unchanged.

For multi-profile windows the optional label is limited to 80 UTF-8 bytes, letters, decimal digits, ASCII spaces and `_ - .`. Labels containing separate combining marks, emoji or unsupported punctuation can give WINDOW_MISMATCH. This conservative check can reject legitimate names and never changes the user's profile.

## Passive Twetris window lookup

Run `build/glide-chrome --find-twetris` alone. This route never activates Chrome or switches tabs. It compares only the exact UTF-8 URL `https://twetch.com/g/twetris` against AXDocument on the signed Chrome process's standard top-level windows. It inspects at most 32 window records and never reads titles, tab lists, web roots or contents. No addresses leave the process. Two observations must agree.

FOUND_BACKGROUND and FOUND_FOREGROUND exit 0 for a stable unique match among reported windows. NOT_FOUND applies only to exposed window documents. Chrome may omit inactive tabs, minimized windows and other Spaces. Multiple stable matches can report bounded counts of matching background and foreground windows (PARTIAL indicates missing metadata), then return AMBIGUOUS, unreadable records block confirmation, and focus changes interrupt the check. Nonzero exit (including a silent watchdog timeout) never proves a match. This metadata cannot establish sign-in, rendering, payment status or gameplay.

When the user explicitly allows choosing any matching background document, use `--pick-twetris` alone. It picks the first confirmed background match in the order returned by Chrome, requires the same matching handles in the same order twice, and rechecks ownership and the URL. PICKED_BACKGROUND is a read-only choice for this invocation. PARTIAL means other documents were unreadable. This does not select a tab in the Chrome UI, persist a handle, change focus or permit game actions. The next invocation must revalidate the current windows.

Both modes treat reordered matching handles as FOCUS_CHANGED. In pick mode NOT_FOUND means no exposed background match, including a foreground-only result. Missing metadata with no verified background match gives INCOMPLETE.
