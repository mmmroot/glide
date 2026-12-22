#!/usr/bin/env python3
"""Times a fixed journey through `glide-chrome session` on the offline fixture. Evidence only, never a gate.

    mac/tests/fixture/serve.sh 47613 &
    python3 mac/tests/fixture/journey.py build/glide-chrome 47613 [popup]

It talks only to the session's standard input and output and names only the loopback fixture. It never answers
Chrome's "Allow remote debugging?" window: whoever runs it does. It reads the frontmost application's bundle id
(`lsappinfo`) to report whether it changed, and starts that small program between commands on purpose, because a
session must survive other programs starting.

With `popup` it then clicks the fixture's "Late popup" button, which opens a window 0.2 s after the click. That
brings Chrome to the front for a moment, on purpose: the session has to close the window, hand focus back to the
application that was in front, and report it with the next command. Run it only when that moment is acceptable.
"""
import atexit, re, statistics, subprocess, sys, time

binary, port = sys.argv[1], int(sys.argv[2])
page = f'http://127.0.0.1:{port}/fixture/'


def front():
    asn = subprocess.run(['lsappinfo', 'front'], capture_output=True, text=True).stdout.strip()
    info = subprocess.run(['lsappinfo', 'info', '-only', 'bundleid', asn], capture_output=True, text=True).stdout
    found = re.search(r'="([^"]*)"', info)
    return found.group(1) if found else '?'


session = subprocess.Popen([binary, 'session'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
count = 0


@atexit.register
def finish():
    # End of input ends the session; it closes the tabs it opened before this script is gone.
    for pipe in (session.stdin, session.stdout):
        try:
            pipe.close()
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


first = session.stdout.readline().strip()
if first != 'READY':
    sys.exit('session: ' + first)
time.sleep(1)  # whoever answered Chrome's window may be handing focus back
before = front()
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
verdict = ''
if sys.argv[3:] == ['popup']:
    before = front()
    notes = run(f'click {handle} {control(listing, "Late popup")}')[0]
    time.sleep(1)
    if notes[-1].endswith(' OK'):
        notes = run(f'observe {handle}')[0]
    time.sleep(0.5)
    want = 'POPUP_CLOSED' if before == 'com.google.Chrome' else 'FOCUS RESTORED'
    verdict = f'late popup: {notes[-2:]}, frontmost application {"unchanged" if front() == before else "CHANGED"}'
    if notes[-2:] != [want, f'DONE {count} FOCUS_TAKEN'] or front() != before:
        sys.exit(verdict + f' (wanted {want} and the same application in front)')
else:
    run(f'close {handle}')
    run('quit')
total = sum(sum(values) for values in times.values())
print('median ms:', {kind: round(statistics.median(values), 1) for kind, values in times.items()}, 'total', round(total, 1))
print('commands answered: 21 of 21; frontmost application changed during', changed, 'of 20 steps;', counted)
if verdict:
    print(verdict)
