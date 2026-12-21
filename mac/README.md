# Glide on the real Mac

This optional command checks the focused Google Chrome page on Apple silicon macOS 14 or later. A separate read-only route, [`tabs` and `tab`](#find-tabs-by-exact-address-in-the-background), finds tabs by exact address without touching focus. The operator must explicitly request the live Mac and approve the public destination. It uses the existing browser session. No VM, browser extension, remote debugging, model connection, account export or background job is needed.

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

## Find tabs by exact address, in the background

`tabs` and `tab` find Chrome tabs at one exact public HTTPS address, including tabs that are not the selected tab of their window. They never activate Chrome, select a tab, navigate, read a page or send input. They take no other flags.

```sh
build/glide-chrome tabs https://example.org/g/demo
build/glide-chrome tab g1-6826-41c86ce0c1da1440-1102360427 https://example.org/g/demo
```

`tabs URL` prints one `TAB <reference> SELECTED|BACKGROUND` line per match and then `MATCHES=<n>`, exit 0. No match prints `NOT_FOUND`. `tab REFERENCE URL` prints `HELD SELECTED|BACKGROUND`, exit 0, when that same tab of that same Chrome launch is still at the address; otherwise `TAB_GONE`, which covers a closed tab, a tab that navigated elsewhere and a Chrome that was relaunched. Every other result is one fixed token with exit 2. The address is never printed.

`BACKGROUND` means only that the tab is not the active tab of its window. `SELECTED` means it is; it does not mean the window is visible or in front. Nothing is claimed about which application the person is using.

### How it reads

This route uses Chrome's own Apple Events scripting interface, not Accessibility. It builds one kind of event, a read (`core/getd`), addressed by process id to the single running Google Chrome that passed the same path and signature checks as the default route. It asks four questions only: the ids of the windows; per window, the ids of tabs whose address equals the one supplied; for those candidates only, their address; and, for a window with a match, the id of its active tab. Chrome does the filtering, so other tabs' addresses and all titles stay inside Chrome. Chrome's comparison ignores letter case, so each candidate's address is compared again here byte for byte and dropped if it differs.

All windows this Chrome process exposes are searched, including other open profiles and Incognito windows. No profile or mode is read or reported.

It needs macOS Automation consent for the calling application to control Google Chrome (System Settings, Privacy & Security, Automation). The command checks that consent without asking; when it is missing it prints `AUTOMATION_UNAVAILABLE` and never raises a prompt. It does not need Accessibility.

### What a result means

Each sample is taken between two identity checks of Chrome (single instance, path, signature, consent) that must be equal, and two samples 350 ms apart must agree; otherwise the result is `TABS_CHANGED`, `CHROME_UNAVAILABLE`, `CHROME_RELAUNCH_REQUIRED` or `INCOMPLETE`. A result describes those two samples. It says nothing about any later moment: a tab can close or navigate immediately afterwards, and no passive reader can see past its last check. A reference is therefore a claim to prove again with `tab` right before relying on it, never a stored fact. Glide keeps no state between runs.

The reference holds Chrome's process id, its launch time and Chrome's own tab id, which stays with a tab while it lives, including when it moves between windows. It carries no address or title. The supplied address is sent to the process that passed validation; if that process were replaced in the instant between a check and a read, the public address could reach another application the caller may automate, and the closing check then discards the result.

Limits: at most 64 windows and 64 matches, an 18 second budget, no page content, title, sign-in state or rendering. A match does not show that a page works or that anyone is signed in.
