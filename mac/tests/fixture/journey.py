#!/usr/bin/env python3
"""Times a fixed journey through `glide-chrome session` on the offline fixture. Evidence only, never a gate.

    mac/tests/fixture/serve.sh 47613 &
    python3 mac/tests/fixture/journey.py build/glide-chrome 47613 [popup] [serve] [picture] [script] [text] [forms]

It talks only to the session's standard input and output and names only the loopback fixture. With `serve` it
starts a kept session (`glide-chrome serve`) instead and hands it every command with its own `glide-chrome send`,
so the times include starting that program; that is the route that keeps working with the screen locked. It never answers
Chrome's "Allow remote debugging?" window: whoever runs it does. It reads the frontmost application's bundle id
(`lsappinfo`) to report whether it changed, and starts that small program between commands on purpose, because a
session must survive other programs starting.

With `popup` it then clicks the fixture's "Late popup" button, which opens a window 0.2 s after the click. That
brings Chrome to the front for a moment, on purpose: the session has to close the window, hand focus back to the
application that was in front, and report it with the next command. Run it only when that moment is acceptable.

With `picture` it first opens the fixture's canvas page, takes two pictures a second apart with a click and a key
in between, and checks that each is a PNG file only this user can read, that a filled one-time-code, password or card field
refuses the picture, and, at the end, that the session removed its pictures. It never opens or prints a picture.
It also clicks at points of a picture (`point`): on a canvas, where the page must list the click at the expected
place, also when scrolled; and on two frames and a new-tab link, which must be refused without a click arriving.
Then it takes the page's sandboxed frame (`frame`) and clicks, types, presses a key and clicks at points in it; the
page lists what arrived. The half of the frame that the page covers, and a filled password field in it, must refuse.

With `script` it evaluates expressions in the canvas page and in its sandboxed frame: `read` must answer the page's
data and must be refused by Chrome for everything that has an effect, with the page unchanged; `script` changes a
drop-down and waits for a promise. With `popup` as well, the window is opened by a `script` instead of the button.

With `text` it does a whole task without a picture: it reads the states of controls, finds a control 700 rows down and
clicks it, and is told what each step changed (`changes`), also when that comes later, on a page that never rests and
after a link; and `picture` must be refused until something is drawn.

With `forms` it chooses from drop-downs, hands over a small file it wrote itself (into a file field, and behind a button),
drags, hovers and waits 6 s for a text, and checks what the page says arrived, and that a refused step changed nothing.
"""
import atexit, os, re, stat, statistics, subprocess, sys, tempfile, time

binary, port, modes = sys.argv[1], int(sys.argv[2]), set(sys.argv[3:])
if modes - {'popup', 'serve', 'picture', 'script', 'text', 'forms'}:
    sys.exit('usage: journey.py BINARY PORT [popup] [serve] [picture] [script] [text] [forms]')
kept = 'serve' in modes
page = f'http://127.0.0.1:{port}/fixture/'


def front():
    asn = subprocess.run(['lsappinfo', 'front'], capture_output=True, text=True).stdout.strip()
    info = subprocess.run(['lsappinfo', 'info', '-only', 'bundleid', asn], capture_output=True, text=True).stdout
    found = re.search(r'="([^"]*)"', info)
    return found.group(1) if found else '?'


session = subprocess.Popen([binary, 'serve' if kept else 'session'], stdin=subprocess.DEVNULL if kept else subprocess.PIPE,
                           stdout=subprocess.PIPE, text=True, bufsize=1)
count = 0


@atexit.register
def finish():
    # End of input ends a session, SIGTERM a kept one; each closes the tabs it opened before this script is gone.
    if kept and session.poll() is None:
        session.terminate()
    for pipe in (session.stdin, session.stdout):
        try:
            pipe and pipe.close()
        except OSError:
            pass
    try:
        session.wait(timeout=10)
    except subprocess.TimeoutExpired:
        session.kill()



def run(line):
    global count
    count += 1
    began = time.perf_counter()
    if kept:
        lines = subprocess.run([binary, 'send'], input=line + '\n', capture_output=True, text=True).stdout.splitlines()
        if not lines or not lines[-1].startswith(f'DONE {count} '):
            sys.exit(f'send: {line.split(" ")[0]}: {lines[-1:]}')
        return lines, (time.perf_counter() - began) * 1000
    session.stdin.write(line + '\n')
    session.stdin.flush()
    lines = []
    while True:
        text = session.stdout.readline()
        if not text:
            sys.exit(f'session ended during: {line.split(" ")[0]} (after {lines[-1:]})')
        lines.append(text.rstrip('\n'))
        if text.startswith(f'DONE {count} '):
            return lines, (time.perf_counter() - began) * 1000


def must(line):
    lines, ms = run(line)
    if not lines[-1].endswith(' OK'):
        sys.exit(f'{line.split(" ")[0]}: {lines[-1]}')
    return lines, ms


def control(lines, name):
    for text in lines:
        found = re.match(r'\[(\d+)\] \w+ "' + re.escape(name) + '"', text)
        if found:
            return found.group(1)
    sys.exit(f'not listed: {name}')


def listed(lines, form):
    for text in lines:
        found = re.fullmatch(r'text "' + form + '"', text)
        if found:
            return found.groups()
    sys.exit(f'not listed: {form}')


def forms():
    """Drop-downs, files, dragging, hovering and waiting; answers a line of evidence."""
    tab = re.search(r'h\d+', must(f'open http://127.0.0.1:{port}/forms/')[0][0]).group(0)
    must(f'wait {tab} got nothing')
    page, took = must(f'observe {tab}')[0], []

    def step(line, *names, want=None, rest=''):
        """One step on named controls: what the page must say arrived, or the refusal, after which it says what it said."""
        asked = f'{line} {tab} ' + ' '.join(control(page, name) for name in names) + rest
        old = listed(must(f'find {tab} got')[0], '(got .*)')
        reply, ms = run(asked)
        if want.isupper():
            if reply[-1].split(' ')[-1] != want or listed(must(f'find {tab} got')[0], '(got .*)') != old:
                sys.exit(f'{line} {names}: {reply[-1]} (wanted {want} and no change)')
            return
        if not reply[-1].endswith(' OK') or not run(f'wait {tab} {want}')[0][-1].endswith(' OK'):
            sys.exit(f'{line} {names}: {reply[-1]}; the page says {must(f"find {tab} got")[0][0]}')
        took.append(f'{line} {ms:.0f}')

    # July begins like January and June: exactly one input and one change must arrive.
    step('click', 'July', want='got 2 change July false')
    step('click', 'July', want='got 2 change July false')
    step('click', 'Alpha', want='got 4 change Alpha true')
    for name in ('Never', 'Much later', 'Bolt'):
        step('click', name, want='NOT_EDITABLE')
    step('click', 'Month', want='CHOOSE_OPTION')
    with tempfile.NamedTemporaryFile('w', prefix='glide ', suffix=' file.txt') as file, tempfile.NamedTemporaryFile('w') as other:
        for each, words in ((file, 'hello'), (other, 'again')):
            each.write(words)
            each.flush()
        step('upload', 'Direct', want='got 5 file direct hello true', rest=' ' + file.name)
        step('upload', 'Choose later', want='got 6 file behind hello true', rest=' ' + file.name)
        # (Another one: Chrome does not tell the page when a field gets the file it already has.)
        step('upload', 'Choose a picture', want='got 7 file behind again true', rest=' ' + other.name)
        step('upload', 'No file', want='NO_FILE_FIELD', rest=' ' + file.name)
        with tempfile.NamedTemporaryFile(prefix='.glide-') as hidden:
            step('upload', 'Direct', want='PROTECTED_FILE', rest=' ' + hidden.name)
    step('drag', 'Handle', 'Bin', want='handle true')
    step('drag', 'Card', 'Bin', want='the card true')
    step('drag', 'Card', 'Far away', want='OBSCURED')
    step('hover', 'Over', want='Only while pointed at')
    step('click', 'Soon', want='Now it is here')
    run(f'close {tab}')
    return 'forms: ' + ', '.join(took) + ' ms'


def points(tab):
    """Clicks at points of a picture of the canvas page; answers a line of evidence."""
    def shot():
        size = re.match(r'PICTURE (\d+) (\d+) ', must(f'picture {tab}')[0][0])
        wide, high = map(int, listed(must(f'observe {tab}')[0], r'page (\d+)x(\d+)'))
        if wide < 880 or high < 520:
            sys.exit('point: the Chrome window is too small for the canvas page')
        scale = int(size.group(1)) / wide
        return lambda x, y: f'point {tab} {int(x * scale)} {int(y * scale)}'
    at, took = shot(), []
    for number, (x, y) in enumerate([(120, 460), (20, 400), (219, 519)], 1):
        took.append(must(at(x, y))[1])
        if listed(must(f'observe {tab}')[0], r'pad (\d+) at (\d+),(\d+)') != (str(number), str(x - 20), str(y - 400)):
            sys.exit(f'point: click {number} did not arrive where the picture shows it')
    for x, want in ((340, 'IN_FRAME'), (560, 'IN_FRAME'), (780, 'OPENS_TAB')):
        answer = run(at(x, 460))[0]
        if answer[-1].split(' ')[-1] != want:
            sys.exit(f'point at {x}: {answer[-1]} (wanted {want})')
    must(f'key {tab} PageDown')
    time.sleep(1)
    answer = run(at(120, 460))[0]
    if answer[-1].split(' ')[-1] != 'STALE':
        sys.exit(f'point after scrolling: {answer[-1]}')
    at = shot()
    took.append(must(at(120, 460))[1])
    lines = must(f'observe {tab}')[0]
    x, y, down = listed(lines, r'last (\d+),(\d+) scrolled (\d+)')
    if (x, y) != ('120', '460') or int(down) < 100 or listed(lines, r'framed (\d+)') != ('0',):
        sys.exit(f'point on the scrolled page: {x},{y} scrolled {down}')
    return f'points: 4 of 4 arrived where the picture shows them (ms {[round(ms) for ms in took]}), one scrolled by {down}; frames, new-tab link and an outdated picture refused'


def frames(tab):
    """Works in the canvas page's sandboxed frame, which sits at 900,400; answers a line of evidence."""
    took, refused, site = [], [], f'http://127.0.0.1:{port}/'

    def sent(line, want):
        """A command whose effect the page must list, in the words the frame reported."""
        took.append(must(line)[1])
        for _ in range(20):
            lines = must(f'observe {tab}')[0]
            if any(re.fullmatch(f'text "board {want}"', text) for text in lines):
                return
            time.sleep(0.05)
        sys.exit(f'frame: {line.split(" ")[0]}: "{want}" did not arrive')

    def refuse(line, want):
        answer = run(line)[0][-1].split(' ')[-1]
        if answer != want:
            sys.exit(f'frame: {line.split(" ")[0]}: {answer} (wanted {want})')
        refused.append(want)

    def shot():
        size = re.match(r'PICTURE (\d+) (\d+) ', must(f'picture {tab}')[0][0])
        wide, high = map(int, listed(must(f'observe {tab}')[0], r'page (\d+)x(\d+)'))
        if wide < 1220 or high < 620:
            sys.exit('frame: the Chrome window is too small for the canvas page')
        scale = int(size.group(1)) / wide
        down = int(listed(must(f'observe {tab}')[0], r'rolled (\d+)')[0])
        return lambda x, y: f'point {inner} {int((900 + x) * scale)} {int((400 + y - down) * scale)}'

    if must(f'observe {tab}')[0].count(f'frame "{site}"') != 1:
        sys.exit('frame: the page does not list its frame')
    inner = re.search(r'h\d+', must(f'frame {tab} {site}')[0][0]).group(0)
    listing = must(f'observe {inner}')[0]
    sent(f'click {inner} {control(listing, "Go")}', r'click go at \d+,\d+ scrolled 0')
    sent(f'type {inner} {control(listing, "Board note")} first', 'note first')
    sent(f'type {inner} {control(listing, "Board note")} second', 'note second')
    sent(f'key {inner} ArrowLeft', 'key ArrowLeft')
    refuse(f'click {inner} {control(listing, "Elsewhere")}', 'OPENS_TAB')
    at = shot()
    sent(at(60, 120), 'click field at 60,120 scrolled 0')
    refuse(at(200, 120), 'OBSCURED')
    sent(f'click {inner} {control(listing, "Low")}', r'click low at \d+,\d+ scrolled [1-9]\d*')
    refuse(at(60, 120), 'STALE')
    refuse(f'click {inner} {control(listing, "Board password")}', 'OBSCURED')  # scrolled back into view, under the cover
    # The same with the page around the frame scrolled a little. (Keys go where the focus is: first back to the page.)
    must(f'click {tab} {control(must(f"observe {tab}")[0], "Add one")}')
    for _ in range(3):
        must(f'key {tab} ArrowDown')
    time.sleep(1)
    if listed(must(f'observe {tab}')[0], r'rolled (\d+)') == ('0',):
        sys.exit('frame: the page did not scroll')
    sent(f'click {inner} {control(listing, "Go")}', r'click go at \d+,\d+ scrolled \d+')
    at = shot()
    sent(at(60, 120), r'click field at 60,120 scrolled \d+')
    refuse(at(200, 120), 'OBSCURED')
    must(f'click {tab} {control(must(f"observe {tab}")[0], "Add one")}')
    must(f'key {tab} Home')
    time.sleep(1)
    if listed(must(f'observe {tab}')[0], r'rolled (\d+)') != ('0',):
        sys.exit('frame: the page did not scroll back')
    must(f'click {inner} {control(listing, "Fill board")}')
    refuse(f'picture {tab}', 'PROTECTED_FIELD')
    must(f'close {inner}')
    must(f'picture {tab}')
    return f'frame: {len(took)} of {len(took)} inputs arrived (ms {[round(ms) for ms in took]}); refused as they must be: {refused}'


def scripts(tab):
    """Evaluates expressions in the canvas page and its frame; answers a line of evidence."""
    took = []

    def answers(line, want):
        lines, ms = run(line)
        took.append(ms)
        if lines[:-1] != [want] or not lines[-1].endswith(' SCRIPT_FAILED' if want.startswith('ERROR') else ' OK'):
            sys.exit(f'{line}: {lines} (wanted {want})')

    look = f'read {tab} [document.getElementById("pick").value, document.getElementById("last").innerText, document.title, ' \
           'location.pathname, store.count, history.length, document.querySelectorAll("*").length]'
    before = must(look)[0][0]
    if not before.startswith('VALUE ["one","last none","Glide fixture: canvas","/canvas/",3,'):
        sys.exit(f'read: {before}')
    answers(f'read {tab} store', 'VALUE {"count":3,"names":["a","b"],"password":"protected","price":0.1}')
    answers(f'read {tab} [...document.querySelectorAll("a")].map(a => a.pathname)', 'VALUE ["/more/"]')
    answers(f'read {tab} (() => {{ let sum = 0; for (const n of [1, 2]) sum += n; return sum }})()', 'VALUE 3')
    effects = ['document.getElementById("add").click()', 'document.getElementById("code").focus()', 'document.title = "x"', 'store.count = 9',
               'document.getElementById("pick").value = "two"', 'document.body.append("x")', 'fetch("/more/")', 'navigator.sendBeacon("/more/")',
               'new Image().src = "/more/"', 'window.open("/more/")', 'alert(1)', 'setTimeout(() => 0)', 'location.href = "/more/"',
               'history.pushState(0, "", "/x")', 'postMessage("x", "*")', 'scrollTo(0, 99)', 'eval("1")', 'new Function("return 1")()',
               'document.forms.x = 1', 'Object.defineProperty(window, "x", {})']
    for effect in effects:
        answers(f'read {tab} {effect}', 'ERROR "EvalError: Possible side-effect in debug-evaluate"')
    if must(look)[0][0] != before:
        sys.exit('read: the page changed')
    answers(f'read {tab} missing', 'ERROR "ReferenceError: missing is not defined"')
    for line in (f'read {tab} document["\\143ookie"]', f'script {tab} document["\\143ookie"]'):
        lines = run(line)[0]
        if not lines[0].startswith('ERROR "SyntaxError: Octal') or not lines[-1].endswith(' SCRIPT_FAILED'):
            sys.exit(f'{line}: {lines}')
    answers(f'script {tab} (() => {{ const p = document.getElementById("pick"); p.value = "two"; p.dispatchEvent(new Event("change")); return p.value }})()', 'VALUE "two"')
    listed(must(f'observe {tab}')[0], 'picked two')
    answers(f'script {tab} (async () => (await fetch("/more/")).status)()', 'VALUE 200')
    answers(f'script {tab} undefined', 'VALUE undefined')
    lines, slow = run(f'script {tab} (() => {{ while (true); }})()')
    if not lines[-1].endswith(' INCOMPLETE') or slow > 6500:
        sys.exit(f'script without an end: {lines[-1]} after {slow:.0f} ms')
    answers(f'read {tab} store.count', 'VALUE 3')
    inner = re.search(r'h\d+', must(f'frame {tab} http://127.0.0.1:{port}/')[0][0]).group(0)
    answers(f'read {inner} [location.pathname, origin, top === self]', 'VALUE ["/canvas/board.html","null",false]')
    # (`read` is refused for trying; only `script` shows that the browser keeps the two apart.)
    lines = run(f'script {inner} top.document.title')[0]
    if not lines or not lines[0].startswith('ERROR "SecurityError:') or not lines[-1].endswith(' SCRIPT_FAILED'):
        sys.exit(f'the frame reads the page around it: {lines}')
    answers(f'script {inner} document.title = "changed"', 'VALUE "changed"')
    run(f'close {inner}')
    # A script that leads the page to another site: it ran, and its answer is not shown.
    lines = run(f'script {tab} (() => {{ location.href = "http://localhost:{port}/more/"; return new Promise(r => setTimeout(r, 400, "x")) }})()')[0]
    after = run(f'read {tab} 1')[0][-1].split(' ')[-1]
    if after != 'LEFT_SITE' or not (lines[0] == 'VALUE withheld' or lines[-1].endswith(' INCOMPLETE')):
        sys.exit(f'script that leaves the site: {lines}, then {after}')
    return f'script: {len(effects)} of {len(effects)} side effects refused for read and the page unchanged; drop-down changed, promise awaited, endless loop ended after {slow:.0f} ms, a page that left: {lines[0]}; median ms {statistics.median(took):.1f}'


def texts():
    """A task from text alone; answers a line of evidence."""
    tab = re.search(r'h\d+', must(f'open http://127.0.0.1:{port}/text/')[0][0]).group(0)
    for _ in range(40):
        listing = must(f'observe {tab}')[0]
        if len(listing) > 400:
            break
        time.sleep(0.05)
    told = '\n'.join(listing)
    for form in ('checkbox "Box" unchecked', 'radio "Radio" checked', 'button "Toggle" unpressed', 'button "Menu" collapsed',
                 'tab "First tab" selected', 'textbox "Wrong" invalid', 'image "A named picture"', 'end of the long text'):
        if form not in told:
            sys.exit(f'text: not told: {form}')
    if not re.fullmatch(r'TRUNCATED 401 \d+', listing[-2]) or 'Row 700' in told:
        sys.exit(f'text: {listing[-2]}')
    took = []

    def step(name, *want, exact=True):
        must(f'click {tab} {control(must(f"find {tab} {name}")[0], name)}')
        lines, ms = must(f'changes {tab}')
        took.append(ms)
        came = [re.sub(r'\[\d+\] ', '', line) for line in lines[:-1] if not line.endswith(' focused')]
        if [line for line in want if line not in came] or exact and len(came) > len(want) + 3:  # (what the step before left, and its focus)
            sys.exit(f'text: after {name}: {came}')
        return ms

    step('Box')
    if not any('"Box" checked' in line for line in must(f'find {tab} Box')[0]):
        sys.exit('text: Box is not told as checked')
    step('Row 700', '- text "nothing yet"', '+ text "pressed Row 700"')
    step('Toggle')
    if not any('"Toggle" pressed' in line for line in must(f'find {tab} Toggle')[0]):
        sys.exit('text: Toggle is not told as pressed')
    step('Menu', '+ button "New item"')
    late = step('Later', '+ text "it came"')
    restless = step('Restless', 'STILL_CHANGING', exact=False)
    must(f'click {tab} {control(must(f"find {tab} Restless")[0], "Restless")}')
    run(f'changes {tab}')
    lines, still = must(f'changes {tab}')
    if lines[0] != 'NO_CHANGES':
        sys.exit(f'text: a page at rest: {lines[:3]}')
    seen = {}
    for part in ('none', 'svg', 'gone', 'dot', 'hidden', 'canvas', 'plain', 'video'):
        # (The page itself puts the part in; `script` only changes the page's address after the #.)
        must(f'script {tab} (location.hash = "{part}", 1)')
        time.sleep(0.2)
        named = [line for line in must(f'changes {tab}')[0] if line.startswith('+ drawn') or line.startswith('+ image')]
        seen[part] = (named, run(f'picture {tab}')[0][-1].split(' ')[-1])
    for part, want in {'none': 'READ_INSTEAD', 'svg': 'READ_INSTEAD', 'gone': 'READ_INSTEAD', 'dot': 'READ_INSTEAD', 'hidden': 'OK', 'canvas': 'OK', 'plain': 'OK', 'video': 'OK'}.items():
        if seen[part][1] != want:
            sys.exit(f'text: picture with {part}: {seen}')
    must(f'click {tab} {control(must(f"find {tab} Same tab link")[0], "Same tab link")}')
    lines = must(f'changes {tab}')[0]
    if lines[0] != 'NEW PAGE' or len(lines) < 3:
        sys.exit(f'text: after a link: {lines[:3]}')
    run(f'close {tab}')
    return (f'text: 700 rows down found and clicked without a picture; changes told in {statistics.median(took):.0f} ms (median), {late:.0f} ms '
            f'when they come 700 ms later, {restless:.0f} ms on a page that never rests, {still:.0f} ms when there are none; {seen}')


first = session.stdout.readline().strip()
if first != 'READY':
    sys.exit('session: ' + first)
time.sleep(1)  # whoever answered Chrome's window may be handing focus back
before = front()
pictures, pictured, pointed, framed, scripted = [], '', '', '', ''
if 'text' in modes:
    print(texts() + f'; frontmost application {"unchanged" if front() == before else "CHANGED"}')
if 'forms' in modes:
    print(forms() + f'; frontmost application {"unchanged" if front() == before else "CHANGED"}')
if 'script' in modes:
    canvas = re.search(r'h\d+', must(f'open http://127.0.0.1:{port}/canvas/')[0][0]).group(0)
    for _ in range(40):
        if any('"picked none"' in text for text in must(f'observe {canvas}')[0]):
            break
        time.sleep(0.05)
    scripted = scripts(canvas) + f'; frontmost application {"unchanged" if front() == before else "CHANGED"}'
    run(f'close {canvas}')
if 'picture' in modes:
    canvas = re.search(r'h\d+', must(f'open http://127.0.0.1:{port}/canvas/')[0][0]).group(0)
    for _ in range(40):
        listing = must(f'observe {canvas}')[0]
        if any('"Add one"' in text for text in listing):
            break
        time.sleep(0.05)
    took = []
    for shot in range(2):
        lines, ms = must(f'picture {canvas}')
        found = re.fullmatch(r'PICTURE (\d+) (\d+) (/.+\.png)', lines[0])
        if not found:
            sys.exit(f'picture: unexpected reply shape ({len(lines)} lines)')
        info = os.lstat(found.group(3))
        with open(found.group(3), 'rb') as file:
            head = file.read(8)
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o7777 != 0o600 or head != b'\x89PNG\r\n\x1a\n':
            sys.exit('picture: not a PNG file of mode 0600')
        pictures.append(found.group(3))
        took.append((round(ms), found.group(1) + 'x' + found.group(2), info.st_size))
        if shot == 0:
            must(f'click {canvas} {control(listing, "Add one")}')
            must(f'key {canvas} ArrowLeft')
            time.sleep(1)
    framed = frames(canvas)
    pointed = points(canvas)
    # (Two more pictures were taken there; the session keeps eight, and this list only the two checked above.)
    must(f'click {canvas} {control(listing, "Fill code")}')
    refused = run(f'picture {canvas}')[0]
    if refused[-1].split(' ')[-1] != 'PROTECTED_FIELD':
        sys.exit(f'picture with a filled one-time-code field: {refused[-1]}')
    run(f'close {canvas}')
    # A page that draws nothing is read instead; pages with a filled password or card field say so first.
    for other in ('more', 'secret', 'card'):
        tab = re.search(r'h\d+', must(f'open http://127.0.0.1:{port}/{other}/')[0][0]).group(0)
        for _ in range(40):
            if len(must(f'observe {tab}')[0]) > 2:
                break
            time.sleep(0.05)
        answer = run(f'picture {tab}')[0]
        if answer[-1].split(' ')[-1] != ('READ_INSTEAD' if other == 'more' else 'PROTECTED_FIELD'):
            sys.exit(f'picture of the {other} page: {answer[-1]}')
        run(f'close {tab}')
    pictured = f'pictures (ms, size, bytes): {took}; refused with a filled code, password and card field; frontmost application {"unchanged" if front() == before else "CHANGED"}'
handle = re.search(r'h\d+', must(f'open {page}')[0][0]).group(0)
for _ in range(40):
    listing = must(f'observe {handle}')[0]
    if any('"Add one"' in text for text in listing):
        break
    time.sleep(0.05)
add, note = control(listing, 'Add one'), control(listing, 'Note')
times = {'click': [], 'type': [], 'key': [], 'observe': []}
changed = 0
for step in range(20):
    kind = 'click' if step < 10 else 'type' if step < 15 else 'key'
    line = {'click': f'click {handle} {add}', 'type': f'type {handle} {note} text {step}', 'key': f'key {handle} Tab'}[kind]
    times[kind].append(must(line)[1])
    changed += front() != before  # also starts a program between commands
times['observe'].append(must(f'observe {handle}')[1])
listing = must(f'observe {handle}')[0]
counted = next((text for text in listing if 'Count' in text or '"10"' in text), '')
if 'picture' in modes:
    # This page has a filled password field beside its ordinary ones.
    refused = run(f'picture {handle}')[0]
    if refused[-1].split(' ')[-1] != 'PROTECTED_FIELD':
        sys.exit(f'picture of the fixture page: {refused[-1]}')
verdict = ''
if 'popup' in modes:
    before = front()
    if 'script' in modes:
        # (This page has a filled password field, so a script needs one without.)
        run(f'close {handle}')
        handle = re.search(r'h\d+', must(f'open http://127.0.0.1:{port}/more/')[0][0]).group(0)
        time.sleep(1)
        notes = run(f'script {handle} (setTimeout(() => window.open("/card/"), 100), 1)')[0]
    else:
        notes = run(f'click {handle} {control(listing, "Late popup")}')[0]
    time.sleep(1)
    if notes[-1].endswith(' OK'):
        notes = run(f'observe {handle}')[0]
    time.sleep(0.5)
    # Nothing is handed focus when Chrome was in front already, or the screen is locked.
    nobody = ('com.google.Chrome', 'com.apple.loginwindow', 'com.apple.ScreenSaver.Engine')
    want = 'POPUP_CLOSED' if before in nobody else 'FOCUS RESTORED'
    verdict = f'late popup: {notes[-2:]}, frontmost application {"unchanged" if front() == before else "CHANGED"}'
    if notes[-2:] != [want, f'DONE {count} FOCUS_TAKEN'] or front() != before:
        sys.exit(verdict + f' (wanted {want} and the same application in front)')
else:
    run(f'close {handle}')
    run('quit')
    if pictures:
        session.wait(timeout=15) if not kept else time.sleep(1)
        left = [path for path in pictures if os.path.lexists(path)]
        pictured += f'; pictures left after quit: {len(left)} of {len(pictures)}'
        if left:
            sys.exit(pictured)
total = sum(sum(values) for values in times.values())
print('median ms:', {kind: round(statistics.median(values), 1) for kind, values in times.items()}, 'total', round(total, 1))
print('commands answered: 21 of 21; frontmost application changed during', changed, 'of 20 steps;', counted)
if pictured:
    print(pictured)
    print(pointed)
    print(framed)
if scripted:
    print(scripted)
if verdict:
    print(verdict)
