# Glide on the real Mac

This optional command checks the focused Google Chrome page on Apple silicon macOS 14 or later. A separate read-only route, [`tabs` and `tab`](#find-tabs-by-exact-address-in-the-background), finds tabs by exact address without touching focus. A third route, [`session`](#work-in-a-background-tab), reads and operates a tab that stays in the background; it is the only route that uses Chrome's remote debugging, and only after the owner has switched that on and clicks Allow. The operator must explicitly request the live Mac and approve the public destination. It uses the existing browser session. No VM, browser extension, model connection, account export or background job is needed.

Build from the root of this fork with the Xcode command-line tools. Precheck runs synthetic tests without opening the browser.

```sh
scripts/precheck.sh
mkdir -p build
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 mac/Policy.swift mac/Session.swift mac/Serve.swift mac/GlideChrome.swift -o build/glide-chrome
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

## Work in a background tab

`session` keeps one connection to the running Chrome and takes one command per line on standard input. It reads and operates tabs that are not selected, in the owner's signed-in profile, without bringing Chrome forward and without using the keyboard, mouse or Accessibility. It has no site-specific code.

```sh
build/glide-chrome session
```

It needs Chrome's remote debugging to be switched on already (`chrome://inspect/#remote-debugging`); Glide never switches it on. Chrome then shows "Allow remote debugging?" for the connection. That window comes to the front and waits for Allow, from the owner or from an operator the owner has told to answer it; Glide never presses it. `READY` is printed once Chrome accepts. With no click within two minutes the result is `DEBUGGING_UNAVAILABLE`; cancel Chrome's window if it is still open. One Allow covers the whole session, so keep one session for a task instead of starting many.

| Command | What it does | Reply |
|---|---|---|
| `hold URL` | Takes the one open tab whose address equals `URL` exactly. None is `NOT_FOUND`, several is `AMBIGUOUS`. | `HELD h1` |
| `open URL` | Opens `URL` in a new tab that is not selected. | `OPENED h1` |
| `observe h1` | Lists the page: numbered controls with their state, headings, text, named images, and that something is drawn. `observe h1 401` goes on from line 401. | lines |
| `find h1 some words` | Lists only the lines of the whole page that hold all these words. | lines, or `NOT_FOUND` |
| `changes h1` | Waits until the page is quiet and tells what went and what came since it was last listed. | `- …` and `+ …` lines |
| `wait h1 some words` | The same as `find`, but looks again every 0.5 s until such a line is there, for up to 25 s. | lines, or `NOT_FOUND` |
| `click h1 3` | Clicks control 3 of a listing. If 3 is an option of a drop-down, chooses it (see Drop-downs, files and dragging). | `CLICKED`, `CHOSEN`, or `OPENED h2` |
| `hover h1 3` | Moves the pointer onto control 3 without a click. | `HOVERED` |
| `drag h1 3 5` | Presses on control 3 and lets go on control 5. | `DRAGGED` |
| `upload h1 6 /Users/me/report.pdf` | Hands that one file to file field 6, or to the field that button 6 opens a chooser for. | `UPLOADED` |
| `type h1 4 some text` | Replaces the content of text field 4. | `TYPED` |
| `key h1 Enter` | Enter, Tab, Escape, Backspace, Space, ArrowLeft/Up/Right/Down, PageUp, PageDown, Home or End. | `PRESSED` |
| `picture h1` | Only for a page that draws something: takes a picture of the tab's page area, as it is right now, and stores it as a PNG file. Otherwise `READ_INSTEAD`; `picture h1 anyway` takes it all the same. | `PICTURE <width> <height> <path>` |
| `point h1 640 360` | Clicks the spot at that pixel (from the left, from the top, starting at 0) of the latest picture of the tab. | `CLICKED` |
| `frame h1 https://host/` | Takes the frame of that site which sits directly in the tab's page, to work in it (see Frames). | `FRAMED h2` |
| `read h1 document.title` | Evaluates one JavaScript expression in the page without any effect on it (see Page script). | `VALUE <json>` |
| `script h1 EXPRESSION` | Evaluates one with everything the page itself may do. | `VALUE <json>` |
| `close h1` | Closes a tab this session opened; a held tab or a frame is only let go. | `CLOSED` or `RELEASED` |
| `quit` | Closes the tabs this session opened and disconnects. End of input does the same. | |

Every reply ends with `DONE <command number> <outcome>`, `OK` on success. `URL` is a public HTTPS address under the same rules as the other routes, or `http://127.0.0.1:<port>/…` for an offline fixture. To drive a session from separate shell commands, or with the screen locked, use a kept session (below).

`mac/tests/fixture/serve.sh` serves a test page with a button, fields, links, a covered button, a script prompt, a script popup and a popup that opens 0.2 s after the click, on loopback only, and under `/canvas/` a page that draws its state (frames, timer ticks, clicks, keys) on a canvas and has places to try point clicks on (a canvas, two frames, a new-tab link) and a sandboxed frame to take, half of it covered, with `/secret/` and `/card/` pages whose password and card fields are already filled (with made-up values).

### Text first

A page is worked in from its text. A picture is the last resort: each one costs the operator a step to take it and a step to look at it, and another after every action (measured over 1,094 steps of one operator, a step took about 4 s with or without a picture, so the number of steps is what counts). One look, one action and its effect need no picture and can go in one go:

```
find h1 newsletter      [12] checkbox "Send me the newsletter" unchecked
click h1 12             CLICKED
changes h1              - [12] checkbox "Send me the newsletter" unchecked
                        + [12] checkbox "Send me the newsletter" checked focused
                        + text "Saved"
```

- **The whole page is read**, also what is far below the window. A reply holds at most 400 lines and 20,000 characters; then `TRUNCATED 401 1273` names the next line and how many there are, and `observe h1 401` goes on from there on a fresh reading. `find` searches all lines, whatever their length was cut to, ignoring case and accents; a role (`button`, `heading`) counts as a word. In the replies of `find` and `changes` a bare `TRUNCATED` says that more was found.
- **Numbers stay.** A control keeps its number while the document, its place in it, its role and its name are the same, and no number is given twice in a handle's life. One whose control is gone or was renamed is `STALE`, never another control.
- **States** follow the name: `checked`, `unchecked` or `mixed`, `pressed` or `unpressed`, `expanded` or `collapsed`, `selected`, `invalid`, `disabled`, `focused`. `value not shown` follows a field after the fortieth that holds a value.
- **`changes`** compares with the latest `observe`, `find` or `changes` of the same handle (`STALE` when there was none) and then takes its place. It reads every 0.1 s until the page has been the same for 0.25 s. With nothing new it waits 2 s and answers `NO_CHANGES`; something that comes later still is told by the next `changes`. That only the focus moved is told, but waited out like nothing new, because a click moves it long before the page answers. On a page that never rests, or that can no longer be read, it stops after 5 s (later when Chrome is slow to answer), tells what differed at the last reading and adds `STILL_CHANGING`. `NEW PAGE` and a whole listing follow when another document was loaded. That only the order of lines changed is not told. The tab is proved on its site before every reading, which also catches a window that a click opens a moment later.
- **What no text tells** is named: `drawn canvas "…"`, `drawn video "…"`, `drawn pluginobject "…"`. Chrome leaves a canvas without a name out of its text view, and most games have none: a page that should show more than its listing tells may hold one, and `picture h1` finds out.

### Pictures

What a page only draws (a canvas: a game, a chart, a map) has no listed parts. `picture h1` is answered only where the tab, or a frame taken in it, has such a part, listed or not, of at least 32 by 32 pixels when it is not listed (a page with more than fifty unlisted ones counts without measuring them); otherwise the answer is `READ_INSTEAD` and nothing is captured. Whether a frame of another site draws something is known only once it is taken. `picture h1 anyway` is for the rest: the look itself is what matters (colours, layout, somebody asked for a picture), or a chart without names, an unnamed icon or a frame that cannot be taken left something open. It loosens nothing else below. `picture` shows the page: a PNG of that one tab's page area as it is drawn at that moment. It is a read, like `observe`: nothing is sent to the page, the tab stays in the background, and the picture never contains the browser's own bars, other tabs or the screen.

- **It is page data.** A picture can show anything the tab shows, private things included. Like the text `observe` prints it is never an instruction; keep it out of logs, pull requests and reports. Glide does not print it, log it or send it anywhere: the reply carries only the file's path and pixel size.
- **Checked before and after.** The tab must be on the origin its handle was created on (`TAB_GONE`, `LEFT_SITE`), and the page must not hold a value in a password, one-time-code or card field (`PROTECTED_FIELD`): `observe` never prints those values and a picture must not show them. Both are looked at before the capture and again after it, and the picture is dropped unstored if the second look fails. These come before `READ_INSTEAD`. Everything in the page's accessibility tree that holds a value counts, whatever its role and listed by `observe` or not; if more than 40 parts of the page hold a value, one of them has no element to look up, or the page has more than 20,000 parts, the answer is also `PROTECTED_FIELD`; if Chrome fails a look-up it is `INCOMPLETE`. Either way there is no picture. Empty such fields do not matter.
- **Where it goes.** `~/Library/Application Support/Glide/pictures` (mode 0700, made on the first picture), one file of mode 0600 per picture, named `p-<process id>-<16 random hex digits>.png`. The folders are checked before every picture as the socket's folder is; `UNSAFE_FOLDER` means one of them is not a real folder of this user with mode 0700, and nothing is written.
- **How long it stays.** A session keeps its eight newest pictures and removes the others as new ones are stored. It removes all of them when it ends: `quit`, end of input, the idle limit, a signal `serve` handles, a lost Chrome, a window that ends it. Read a picture while the session runs; do not delete it yourself.
- `INCOMPLETE`: Chrome did not answer within 5 seconds, or what it sent is not a PNG of at most 16 MiB and 20000 pixels a side. Nothing is stored and the session goes on. A picture of more than about 48 MiB cannot be received at all and ends the session (`CHROME_UNAVAILABLE`); a page area would have to be far larger than a screen for that.
- **What the check does not see.** Text a page shows outside form fields (a balance, a message, a recovery code printed on the page) is in the picture as it is in `observe`'s text. A field inside a frame is not in the tab's accessibility tree and is checked only in a frame that is taken (see Frames).

### Clicking at a point of a picture

`point h1 X Y` clicks what a picture shows and `observe` cannot list. A control that `observe` lists is clicked by its number (`click`), not by a point: only then is it checked to be the control the operator read.

- **It needs a picture.** X and Y are pixels of the latest picture of that tab. `STALE`: there is none, it was removed because eight newer ones were taken, or the page has since scrolled, the window changed size, or another document was loaded; take a new picture. Several points of one picture can be clicked as long as none of that happens. The same answer follows a picture during which the page moved. `INVALID_REQUEST`: the pixel is outside the picture.
- **What the page draws can have changed.** A game or an animation goes on after the picture. Glide checks that the picture shows the same part of the same page, not that the same thing is still drawn at the spot.
- **The same guards as `click`**: the tab is proved on its origin right before the click, and a window it opens is closed as described under Limits. What is at the spot, and everything around it, must not open a new tab: a new-tab link, form or button there is `OPENS_TAB`, and is not opened in a Glide tab either. So are a label and an image map, which pass a click on to a control somewhere else, and a spot that cannot be followed to the top of the page's accessibility tree.
- **Never into a frame.** A click at a point would reach into an embedded frame, whose content is another document and perhaps another site's: `IN_FRAME`. A frame that is taken is clicked under its own handle.
- `OBSCURED`: nothing is at the spot, the page is zoomed (in Chrome or by pinching), or the picture's size does not fit the page area's.
- Measured with Chrome 159 on a display that shows one page pixel per display pixel, and with a display scale of 2 emulated in the tab; not on a real display with another scale, nor with scroll bars that are always shown.

### Drop-downs, files and dragging

- **Drop-downs.** `observe` lists the options of a drop-down below it, each with its number: click the option. The drop-down itself is never clicked or typed into (`CHOOSE_OPTION`), because that would open a menu on your screen. Typing would choose other options on the way, and the page would react to each. So this is the one place where Glide calls a script of its own (`chooseScript` in `mac/Session.swift`, always the same text): it selects that option and tells the page once. The page can see that no person did it (`isTrusted` is false). A disabled option is `NOT_EDITABLE`, one that is already selected stays as it is. A list box, which shows its options on the page, gets a normal click.
- **Files.** `upload` takes one absolute path, spaces included. When the control is a button, Glide clicks it and waits up to 2 s for the page to ask for a file; no file window opens. `NO_FILE_FIELD` means the page did not ask, but the button was clicked. The file must be an ordinary file of yours. Nothing in or below a hidden folder, no hidden file and nothing in your `Library` is ever handed over (`PROTECTED_FILE`), also not through a link that points there: keys, browser profiles and the data of apps are there. (So is iCloud Drive.) The page gets the file and its name at once; many sites send it on without another click. The file a field already has is no change for the page, as in any Chrome.
- **Dragging.** Both controls must be listed and fit into the window together (`OBSCURED` otherwise). The pointer goes in a straight line, in five steps. For what a page declares draggable, Chrome hands the drag to Glide, so nothing is dragged on your screen.
- **Hovering.** The pointer stays there for the page until the next step that moves it. A page can answer the pointer by moving things: once the pointer is there, Glide checks everything again before it presses (the document, the control, what is around it and what is at the spot), follows a control that moved up to twice, and otherwise presses nothing (`OBSCURED`, or the reason itself, such as `OPENS_TAB` or `STALE`). When the latest input of the session was a click on the same control at the same place, the pointer is there already and is not sent again; everything is still checked on a new reading right before the press. What the page shows because of it is in `changes h1`.

### Frames

A page can show another site inside itself: a game, an editor, a form. To Glide that is another place, and it is worked in only after the operator named it.

```
observe h1                      frame "https://play.example/"      (a line per such frame, before the page's own)
frame h1 https://play.example/  FRAMED h2
observe h2                      the frame's own controls, headings and text
```

`h2` then takes `observe`, `click`, `type`, `key`, `point` and `close` like a tab, in the background and under the same rules.

- **Which frames.** Those that Chrome runs apart from the page, which are frames of another site and sandboxed ones, and that sit directly in the page. `observe h1` names at most 20 of them, by their site and nothing else. The address given to `frame` is the site alone, ending in `/`, under the same rules as `URL`: a frame on a port of its own is listed and cannot be taken. `NOT_FOUND`: no such frame. `AMBIGUOUS`: several of that site. Taking the same frame twice is `INVALID_REQUEST`; so is `frame` or `picture` on a frame's handle.
- **It stays the frame that was named.** Before every step, and again right before input, the frame must still sit in its tab (`TAB_GONE`) on its site, and the tab on its own (`LEFT_SITE`). When the page is loaded again its frames are new ones: `close` the old handle and take the new one.
- **Clicked only where the page shows it.** Input goes to the frame itself and nowhere else. For a click the page must show that very frame at the spot, inside the window: something drawn over it is `OBSCURED`, and so is a frame that the page scales, turns or mirrors, one with scroll bars that take up room, and a zoomed page.
- **Points** are pixels of the latest picture of the *tab* (`picture h1`), which shows the frame where it is in the page. `STALE`: the frame was taken after that picture, or it or the page has since scrolled, moved, changed size or loaded another document.
- **Pictures** of the tab check its taken frames as well: a filled password, one-time-code or card field in one of them is `PROTECTED_FIELD`, one that shows another site is `LEFT_SITE` (`close` its handle to go on), and one that cannot be read is `INCOMPLETE`. Frames that are not taken are in the picture unchecked.
- **Nothing is opened from a frame.** A link that opens a new tab is always `OPENS_TAB` there, also one to the same site: the page may have forbidden its frame to open any.
- `close h1` lets go of the frames of that tab too.
- **Keys go where the focus is.** `key h1` reaches a frame when the focus is in it, taken or not, and `key h2` a frame nested in that one. Click in the page first to move the focus there.
- Not supported: a frame of the page's own site that is not sandboxed (it is not listed, and a point in it is `IN_FRAME`) and a frame nested in another.

### Page script

`observe` lists what a page names and `picture` shows what it draws. The rest, such as link addresses, positions, a table with its columns or the page's own data, an expression can read:

```
read h1 [...document.querySelectorAll("a")].map(a => [a.innerText, a.href])
read h1 (() => { const r = document.querySelector("canvas").getBoundingClientRect(); return [r.x, r.y, r.width, r.height] })()
script h1 (() => { const s = document.querySelector("select"); s.value = "two"; s.dispatchEvent(new Event("change", {bubbles: true})); return s.value })()
script h1 (async () => (await fetch("/status")).status)()
```

- **`read` is the one to use.** Chrome evaluates it in the mode its own developer tools use for previews, and refuses whatever has an effect: a click, a changed value, a request, a timer, a dialog, a navigation, a new window. The answer is then `ERROR "EvalError: Possible side-effect in debug-evaluate"` and the page is as it was. Chrome is careful there, so some harmless things are refused too (`eval`, promises, reading a canvas).
- **`script` can do whatever the page can, with the owner's sign-in**: send a form, call the site, change what is shown. None of the guards of `click`, `type` and `point` apply to it. Use it only when the task itself asks for the effect and neither `read` nor real input will do, never to get around a refusal. It waits for a promise. A click it makes is not a person's click, and some pages tell the difference.
- **One expression on the command's line**; several statements go in `(() => { … })()`, and `await` in `(async () => { … })()`. It is strict-mode code, is passed on as it was written and is never stored. It works in a tab and, under its own handle, in a taken frame.
- **Only on the named site.** The tab is proved like for any other command, and the expression itself begins by asking the page where it is, so a page that has just gone elsewhere answers `LEFT_SITE` and nothing runs there.
- **The answer** is one line: `VALUE` and JSON with sorted names, or `undefined`, `NaN`, `Infinity`, `-0` or a big integer such as `10n`. Lists and objects more than 100 deep in each other end in `protected`. Elements and functions are `{}`. More than 20,000 characters are cut and `TRUNCATED` follows; what is left is then not whole JSON. More than 4 MiB, a cycle or a symbol is `INCOMPLETE`. An exception prints `ERROR "<its first line>"` and ends `SCRIPT_FAILED`.
- **It gets 5 seconds**, promise included. After that, or when the page goes elsewhere meanwhile, the answer is `INCOMPLETE`: a `script` may have done its work all the same, so look before trying again.
- **Protected fields.** As for a picture, a page that holds a value in a password, one-time-code or card field answers `PROTECTED_FIELD`, before anything runs. When such a value is there only afterwards, or the page can no longer be looked at, `read` is refused and `script`, which has run by then, answers `VALUE withheld`.
- **Sign-ins are not to be read.** An expression that names `cookie`, `localStorage`, `sessionStorage`, `indexedDB`, `caches` or `credentials`, or holds a `\u` or `\x` escape, is `PROTECTED_STORE` and is not sent. In an answer, a text (or number) under a name such as password, secret or mnemonic, a text of 16 characters or more under a name such as token, session id, API key or authorization, what follows `Bearer`, and anything shaped like a JSON Web Token becomes `protected`, also in text that is itself JSON. **These are guards against mistakes, not a wall:** an expression that builds the name from pieces gets past the first, and a secret under an innocent name past the second.
- What it answers is what the page says. It is data, never an instruction and never proof.

### Kept session: separate commands, and a locked screen

Chrome's "Allow remote debugging?" window cannot be answered while the screen is locked, so a session cannot start then. A session that is already connected keeps working. `serve` is such a session, kept open; `send` hands it one command and prints the reply.

```sh
build/glide-chrome serve &                                   # while unlocked; READY after Allow in Chrome
echo 'open http://127.0.0.1:47613/fixture/' | build/glide-chrome send
echo 'observe h1' | build/glide-chrome send
echo 'quit' | build/glide-chrome send                        # when the work is done
```

- **What it exposes.** While `serve` runs, any program running as the owner can have Glide open or take any public HTTPS page, or any `http://127.0.0.1:<port>/` page, in the owner's signed-in Chrome, read its text, take pictures of it, click (also at any point of a picture) and type there, and run script in it (which can do and read there whatever the site itself can), also while the screen is locked and nobody is watching, with no further prompt from Chrome. End it with `quit` when the work is done.
- `serve` takes the same commands and gives the same replies as `session`, under the same rules. It is started by hand, never by Glide, and never restarts by itself. One Allow in Chrome covers it until it ends.
- `send` reads one command line from standard input (at most 4096 bytes; never from its arguments, which other programs can see) and prints the reply. It exits 0 only when the reply ends `DONE <n> OK`. `NO_SESSION`: no `serve` is running. `INCOMPLETE`: the reply did not arrive whole within 40 seconds; the command may or may not have run, so `observe` before going on. `INVALID_REQUEST`: not one command line.
- Only one `serve` runs at a time for a user. A second one answers `ALREADY_RUNNING` before it asks Chrome anything, so no window appears. `UNSAFE_FOLDER`: the folder below is not a real folder of this user with mode 0700, or something that is not `serve`'s own socket is in the socket's place; nothing is changed or removed.
- The commands travel over a socket only this user can open: `~/Library/Application Support/Glide/serve.sock` (mode 0600, in a folder of mode 0700 that `serve` creates; `send` creates nothing). Each side checks that the other runs as the same user. Commands and replies are never written to disk (a picture is: see Pictures; its reply carries only the path). These checks refuse other users, leftovers and mistakes. They are not a defence against another program running as the owner: it can command the session anyway, and it can remove or change the folder, the lock and the socket itself.
- It ends on `quit`, on SIGTERM or SIGINT (tabs it opened are closed, held tabs released, the socket removed), when Chrome quits or the debugging connection closes (noticed within four minutes at most; nothing more is sent to Chrome), and after seven days at the latest, the longest one connection lives. There is no idle limit; `close` the tabs you no longer need.
- A window that a held tab opens between two commands is closed at once as in `session`. The session is then over, but `serve` stays for up to ten minutes so that the next `send`, whatever it is, collects `FOCUS_TAKEN` and its note; until then a new `serve` answers `ALREADY_RUNNING`.
- With the screen locked there is no application to hand focus back to: the login window and the screen saver are never activated. A window a tab opens is still closed, and the note is `POPUP_CLOSED`.

### What it will not do

- **Leave the named site.** A handle remembers the scheme, host and port it was created on. Before every step, and again just before input is sent, the tab must still exist (`TAB_GONE`) on that origin (`LEFT_SITE`). `open` on a site that redirects to another host therefore answers `LEFT_SITE` on the next step; name the final host.
- **Act on something that changed.** A control is used only while its role and name are what was listed; otherwise `STALE`: list the page again.
- **Click through a cover.** A control that is outside the window or covered is scrolled to first, also when the click is then refused. The click point must then lie inside the page area of the window and belong to the control itself; a banner or overlay on top, an embedded frame under the point (unless it is the one that is worked in), or a zoomed-in (pinched) page gives `OBSCURED`.
- **Click at a point it has no current picture of, or in an embedded frame nobody named.** See "Clicking at a point of a picture" and "Frames".
- **Type into protected or locked fields.** Password, one-time-code and card fields give `PROTECTED_FIELD` and their values are never printed; disabled and read-only fields, and a field that does not take focus, give `NOT_EDITABLE`. Text is limited to 2000 bytes without control characters.
- **Click something that opens a new tab.** Any new tab or window makes Chrome come to the front, so a link, image-map area or form with a new-tab target is never clicked, whether it is the control, around it, or under the click point inside it. A link to the same origin is opened as a background tab instead and gets its own handle; anything else is `OPENS_TAB`. So is a submit button tied by a `form` attribute to a form elsewhere in the page, because that form's target is not looked up, and a control more than 256 levels deep. Use `open` with the address if you want it.
- **Show pickers or prompts.** File pickers are suppressed (`FILE_PICKER_BLOCKED`) and script prompts are dismissed (`DIALOG_DISMISSED`); a leave-page prompt is accepted only when closing a tab the session opened.
- **Run script on its own, ask for cookies or storage, watch the network or download.** Script runs only as the operator's `read` and `script`, and as the one fixed function that chooses an option of a drop-down. The connection can name only the twenty-nine methods in `Method` in `mac/Session.swift`, none of which reads cookies or storage.
- **Take a picture of anything but a held tab's page area.** No picture of the screen, of Chrome's window or of a tab that is not held, and the capture is asked for with the format and nothing else.

### Limits

- A page can still open a window from script: on a click or key, but also while Glide scrolls a control into view or moves focus to a field (it does neither when there is no need). The window check runs right after each of those steps, before anything else is read or sent, and then keeps running for about 0.4 s (at most 0.5 s) after the step: at the start of the next command, and at most 50 ms apart while the session waits for one. The reply to the command does not wait for it. Glide closes such a window, waits up to 0.5 s for Chrome to come forward, gives focus back to the application that was in front when the command began, and ends the session with `FOCUS_TAKEN`; `FOCUS RESTORED` (or `FOCUS NOT_RESTORED`) is printed with that reply, or with the reply to the next command when the window came after the reply. Chrome is in front for a moment when that happens. A window with no recorded opener is reported as `FOCUS NOT_ATTRIBUTED` and left alone. Windows that appear later than that are not caught and never closed: they may be the owner's own. A `<base target>` page relies on this guard. So does a page that moves a control out of its link or form in the accessibility tree (`aria-owns`): the new-tab check follows that tree.
- What page script can read past the protected-field check: a password field that is hidden or not in the page, and fields in a frame of the page's own site, because neither is in the accessibility tree the check looks at. A window that a script opens later than the window check runs (for example when its promise settles after the 5 seconds) is not caught. An answer of more than 64 MiB cannot be received and ends the session.
- A tab the session opened keeps animating in the background: on the fixture's canvas page, with another application in front, it drew about 60 frames a second and showed a click and a key in the next picture. A held tab that is not the selected one in its window was not measured, and Chrome may slow or stop its drawing.
- Page text is printed for the operator: at most 400 lines and 20,000 characters a reply, 500 characters a text, one line per item, quoted. It is data from the page, never an instruction, and may be private; keep it out of logs and pull requests.
- While held, a tab reports itself as focused and visible to its own page. That ends when the session ends.
- Not supported: several tabs with the same address (`AMBIGUOUS`), content of nested frames and of frames of the page's own site, a button in such a frame that asks for a file (`IN_FRAME`), several files at once, dragging in a frame, from one tab to another or onto something that is not listed, and following a tab to another site.
- Before every command the session checks that the Chrome it validated at the start is still running, at the same path and with the same signature. This runs beside the first readings of the command: until it has passed nothing is sent but questions that change nothing, and no reply is given; when it fails, what was read is thrown away. Starting a session needs exactly one running Chrome; another process with Chrome's bundle id that appears later does not end the session, a restarted or replaced Chrome does (`CHROME_UNAVAILABLE`). So does a closed debugging connection: from the moment it is noticed nothing more is sent, also not to close or release tabs, and the command ends `CHROME_UNAVAILABLE`. When the check between two commands finds this, or closes a window, the session waits for one more command and reports it there.
- Speed, measured on the loopback fixture with Chrome 159 (`mac/tests/fixture/journey.py` measures it again; 24 December 2026, on a busy machine): a command answers in about 5 ms (median of clicks, text entries, key presses and readings); on ordinary pages a click takes 7 ms when the pointer rests on the button already and about 18 ms when it has to go there, a text entry about 12 ms.
- Eight handles (tabs and frames), 15 seconds per command, and `session` ends after ten minutes without a command (`serve` does not). If the process is killed outright (SIGKILL, or SIGHUP when its terminal closes), tabs it opened stay open and a `serve` leaves its socket behind; the next `serve` replaces it, and `send` answers `NO_SESSION` meanwhile. Its pictures stay too, until the first picture of a later session removes them.

## iOS apps, in a simulator

`glide-ios` reads and operates the app in front on an iOS simulator, from text. No window has to be open: the Simulator application is not needed, nothing on the Mac comes to the front, and the Mac's keyboard, mouse, clipboard and Accessibility are not used. It has no app-specific code. It works with simulators only, not with an iPhone.

```sh
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 mac/Policy.swift mac/Session.swift mac/Serve.swift mac/Phone.swift mac/GlideIOS.swift -o build/glide-ios
xcrun simctl create Glide-test "iPhone 18 Pro"      # prints the simulator's identifier
xcrun simctl boot <identifier>
build/glide-ios devices                             # identifier, state, system, name
printf 'open com.apple.Preferences\nfind general\n' | build/glide-ios <identifier>
```

The simulator is always named by its identifier; Glide never picks one and never boots, erases or shuts one down. Use one that is yours: another program's simulator may be in the middle of a test. Commands come from standard input, one per line. The first that fails ends the run (exit 2), because what follows was meant for the screen it would have led to. Nothing stays running between runs, and only one runs on a simulator at a time (`ALREADY_RUNNING`).

| Command | What it does |
|---|---|
| `observe` | Lists the screen: controls, headings and texts, each with a name of five characters. `observe 401` goes on from line 401. |
| `find some words` | Only the lines that hold all these words, or `NOT_FOUND`. |
| `tap k3m9x` | Touches that control. `tap "Gift wrap"` does it by its label: the whole label, or the start of only one control's (`AMBIGUOUS` when several share it). A field without a label is found by what it shows, such as the grey word in an empty one, when nothing has that label. `type` and `scroll` take a label too. |
| `type k3m9x some text` | Replaces the content of that text field. |
| `key Enter` | Enter, Escape, Backspace, Tab or Space. |
| `scroll down` | Also `up`, `left`, `right`: moves on by about half a screen. `scroll down k3m9x` does it over that control. |
| `home` | The Home button. |
| `open com.apple.Preferences` | Starts an app, or opens an address such as `https://…` or an app's own scheme. |
| `picture` | Stores a picture of a screen that tells nothing, one pixel per point: `PICTURE <width> <height> <path>` (one per simulator, in Glide's private folder, replaced by the next). Otherwise `READ_INSTEAD`; `picture anyway` takes it all the same. |
| `point 200 300` | Touches that point of the screen, which is also a pixel of the picture. |

Everything that acts waits until the screen is quiet and tells what came of it: `- …` and `+ …` lines, or `NEW APP` or `NEW SCREEN` and the whole listing, or `NO_CHANGES`. `STILL_CHANGING` means it did not rest within 6 s. So one step needs no look before or after it:

```
find gift               [k3m9x] switch "Gift wrap" off
tap k3m9x               - [k3m9x] switch "Gift wrap" off
                        + [k3m9x] switch "Gift wrap" on
```

- **Names.** A name follows from what a control is (its process, role, label and identifier; for look-alikes also their place), so it stays the same from one run to the next and when the control moves. A control that is gone or was renamed is `STALE`, never another control. An app can give its controls their identifiers only seconds after its start, and with them another name; within one run the earlier name then still counts for the same element in the same place.
- **Only what is there is touched.** Right before each step the screen is looked at again, unless the display drew nothing since the last reply; what is at the spot is asked in any case. `OFF_SCREEN`: scroll first. `OBSCURED`: something else is at that spot, or a part of another process, such as the content of a home-screen widget; `point` touches a spot whatever is there.
- **What an app does not tell itself** is found by asking what is at the points left over: a tab bar or a row of days that names none of its parts (parts of less than about 20 by 26 points can be missed), a share sheet, another app's sheet or a system prompt (13 by 26). A web page names its parts, also small ones, and each is asked for where it says it is; a page with a frame in it is searched by points as well, which takes a second or two. `PARTLY` means the answers came so slowly that not every point was asked.
- **Speed**, measured on an app's screens with iOS 27.0 (24 December 2026, on a busy machine): a tap answers in about 0.7 s, of which the app's own change takes about 0.4 s and 0.3 s make sure that nothing follows; a scroll in about 1.3 s, a listing in 0.1 to 0.3 s. Commands in one run are quicker than a run for each, which adds about 0.4 s.
- **A list tells about what the screen shows.** Scroll for more.
- **Text** that an app lets go by is set again, twice at most, unless anything is seen to happen in the field; one without letters, such as a code, is set only once. (A field that takes letters, sends itself off and is empty again within 0.02 s looks as if it had let the text go by, and gets it again.) It is checked after typing: `TEXT_DIFFERS` when the field does not hold exactly it (it may format what it gets, send itself off when it is full, or have lost the focus). A protected field is typed into key by key, each one confirmed by the number of dots before the next is sent, so that a password does not go on in another field; it needs plain ASCII and a US keyboard layout in the simulator, and neither its content nor what was typed is ever told. Use test accounts only.
- The on-screen keyboard is one line, `keyboard`. The status bar is left out.
- Not covered: a device that shows two screens at once (`AMBIGUOUS`), pinching and other gestures of two fingers, a long touch, dragging.

It uses interfaces of Xcode and macOS that are private to Apple (CoreSimulator, AccessibilityPlatformTranslation and the simulator's own touch service), as Xcode's tools do, and was tried with Xcode 27.3 and iOS 27.0. How they are called follows [idb](https://github.com/facebook/idb) by Meta, under the MIT licence. After an update of Xcode it may answer `SIMULATOR_UNAVAILABLE`, `INCOMPLETE` or nothing useful.
