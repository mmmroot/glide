"""Plays the free puzzle of https://twetch.com/g/twetris through Glide, in a background tab.

Glide does all the work in the browser: pictures in, keys out. This script only reads the pictures and chooses the
moves. It never starts a paid game: it clicks one button, and only when that button looks like the stored picture of
PLAY FREE, and before each move it checks that the free puzzle's own header is on the screen.
"""
import os
import re
import subprocess
import sys
import time
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
GLIDE = os.environ.get('GLIDE', os.path.join(HERE, '..', '..', 'build', 'glide-chrome'))
PAGE, FRAME = 'https://twetch.com/g/twetris', 'https://play.twetch.com/'

# Places as they were in one picture, in which the game was MIDDLE from the left and went from UPPER down by HEIGHT.
# The game grows with the height of the window, so in another picture the same places are found by scaling (`area`).
MIDDLE, UPPER, HEIGHT = 907, 101, 684
PLAY_FREE = {'play-free.png': (777, 629)}
HEADER = {'moves-left.png': (746, 158), 'puzzle-goal.png': (875, 117)}
LEFT, TOP, CELL = 763.5, 190.5, 28.9
NEXT = (1005, 136, 1080, 172)
ROWS, COLUMNS = 20, 10
ALIKE = .75  # Measured: the right writing gives .84 or more at two window sizes, anything else at most .58.

COLOURS = {'I': (40, 210, 230), 'O': (250, 215, 30), 'T': (200, 80, 235), 'S': (80, 210, 20), 'Z': (250, 75, 105),
           'J': (75, 125, 250), 'L': (250, 145, 20)}
SHAPES = {'I': ['####'], 'O': ['##', '##'], 'T': ['.#.', '###'], 'S': ['.##', '##.'], 'Z': ['##.', '.##'],
          'J': ['#..', '###'], 'L': ['..#', '###']}


class Stop(Exception):
    pass


# --- Reading a picture. `pixel` answers the colour at a place.

def area(size, pixel):
    """Where the game is on its start screen: its middle, its upper edge and its height; None if it is not there."""
    def game(x, y):
        red, _, blue = pixel((x, y))[:3]
        return red < 70 and 40 < blue < 210

    def edge(x, y, step):
        """The last place of the game going up or down; lines of up to five pixels do not end it."""
        last = y
        while 0 <= y < size[1] and abs(y - last) <= 6:
            if game(x, y):
                last = y
            y += step
        return last
    row, widest, begin = size[1] - 30, (0, 0), None
    if row < 0:
        return None
    for x in range(size[0] + 1):
        if x < size[0] and game(x, row):
            begin = x if begin is None else begin
        elif begin is not None:
            widest, begin = max(widest, (begin, x), key=lambda run: run[1] - run[0]), None
    if not 500 < widest[1] - widest[0] < 700:
        return None
    upper, lower = edge(widest[0] + 6, row, -1), edge(widest[0] + 6, row, 1)
    return sum(widest) / 2, upper, lower - upper + 1


def scaled(place, at):
    """A place of the picture the numbers above come from, in a picture with the game at `place`."""
    middle, upper, height = place
    return middle + (at[0] - MIDDLE) * height / HEIGHT, upper + (at[1] - UPPER) * height / HEIGHT


def alike(one, other):
    """How well two rows of colours follow each other: 1 is the same. 0 if one is much brighter or paler, as under a
    dialog that dims the game. Measured: the right writing differs by at most 5 in brightness and 3 % in contrast."""
    middle, centre = sum(one) / len(one), sum(other) / len(other)
    spread, wide = sum((a - middle) ** 2 for a in one), sum((b - centre) ** 2 for b in other)
    if not spread or not .8 < (wide / spread) ** .5 < 1.25 or abs(middle - centre) > 15:
        return 0
    return sum((a - middle) * (b - centre) for a, b in zip(one, other)) / (spread * wide) ** .5


def read(pixel):
    """The board as rows of 0 and 1, or None while something is drawn over it or fades."""
    board = [[0] * COLUMNS for _ in range(ROWS)]
    for row in range(ROWS):
        for column in range(COLUMNS):
            bright = max(pixel((int(LEFT + (column + .5) * CELL), int(TOP + (row + .5) * CELL))))
            if bright >= 170:
                board[row][column] = 1
            elif bright > 130:
                return None
    return board


def split(board):
    """The falling piece and the board without it. The piece is the highest group, of four cells that touch no other."""
    for row in range(ROWS):
        for column in range(COLUMNS):
            if not board[row][column]:
                continue
            piece, todo = {(row, column)}, [(row, column)]
            while todo:
                r, c = todo.pop()
                for near in ((r + 1, c), (r - 1, c), (r, c + 1), (r, c - 1)):
                    if 0 <= near[0] < ROWS and 0 <= near[1] < COLUMNS and board[near[0]][near[1]] and near not in piece:
                        piece.add(near)
                        todo.append(near)
            if len(piece) != 4:
                return None
            return piece, [[0 if (r, c) in piece else board[r][c] for c in range(COLUMNS)] for r in range(ROWS)]
    return None


def next_shape(pixel):
    votes = {}
    for x in range(NEXT[0], NEXT[2], 3):
        for y in range(NEXT[1], NEXT[3], 3):
            colour = pixel((x, y))
            if max(colour) > 170 and min(colour) < 150:
                name = min(COLOURS, key=lambda name: sum((a - b) ** 2 for a, b in zip(COLOURS[name], colour)))
                votes[name] = votes.get(name, 0) + 1
    return shape(max(votes, key=votes.get)) if votes else None


# --- Choosing a move.

def normal(cells):
    top, left = min(r for r, _ in cells), min(c for _, c in cells)
    return frozenset((r - top, c - left) for r, c in cells)


def shape(name):
    return normal({(r, c) for r, line in enumerate(SHAPES[name]) for c, mark in enumerate(line) if mark == '#'})


def turned(piece):
    height = max(r for r, _ in piece)
    return normal({(c, height - r) for r, c in piece})


def drops(board, piece):
    """Every way to drop the piece: full lines, left column, the turned piece, the board after it."""
    seen = set()
    for _ in range(4):
        if piece not in seen:
            seen.add(piece)
            height, width = max(r for r, _ in piece) + 1, max(c for _, c in piece) + 1
            for left in range(COLUMNS - width + 1):
                def fits(top):
                    return top + height <= ROWS and not any(board[top + r][left + c] for r, c in piece)
                if not fits(0):
                    continue
                top = 0
                while fits(top + 1):
                    top += 1
                after = [row[:] for row in board]
                for r, c in piece:
                    after[top + r][left + c] = 1
                kept = [row for row in after if not all(row)]
                lines = ROWS - len(kept)
                yield lines, left, piece, [[0] * COLUMNS for _ in range(lines)] + kept
        piece = turned(piece)


def score(board, lines):
    heights = [next((ROWS - r for r in range(ROWS) if board[r][c]), 0) for c in range(COLUMNS)]
    holes = sum(not board[r][c] for c in range(COLUMNS) for r in range(ROWS - heights[c], ROWS))
    uneven = sum(abs(a - b) for a, b in zip(heights, heights[1:]))
    return .76 * lines - .51 * sum(heights) - 1.2 * holes - .18 * uneven - (50 if max(heights) > 15 else 0)


def choose(board, piece, following=None):
    """The left column and the turned piece of the best drop, looking one piece ahead."""
    def worth(drop):
        later = max((score(d[3], d[0]) for d in drops(drop[3], following)), default=float('-inf')) if following else 0
        return score(drop[3], drop[0]) + later
    best = max(drops(board, piece), key=worth, default=None)
    if best is None:
        raise Stop('no room for the piece')
    return best[1], best[2]


def turns(piece, wanted):
    """How many turns lead from one shape to the other; None if none do."""
    for count in range(4):
        if piece == wanted:
            return count
        piece = turned(piece)
    return None


# --- Playing, through Glide's kept session.

def send(line):
    return subprocess.run([GLIDE, 'send'], input=line + '\n', capture_output=True, text=True, timeout=30).stdout.splitlines()


def done(line):
    reply = send(line)
    if not reply or not reply[-1].endswith(' OK'):
        raise Stop(f'{line.split()[0]}: {reply[-1] if reply else "no reply"}')
    return reply


def entries(tab):
    """The entries of this game, anyone's, in the site's public list of transactions."""
    # (After the closing quote Glide tells the link's state, such as `focused`. That is not part of the entry.)
    found = (re.match(r'\[\d+\] (link "\d\d:\d\d game .* to .*twetris.*")', line, re.I) for line in done('observe ' + tab))
    return Counter(entry.group(1) for entry in found if entry)


class Game:
    def __init__(self):
        from PIL import Image
        self.image = Image
        self.pieces, self.size, self.place = 0, None, None
        self.tab = done('open ' + PAGE)[0].split()[1]
        self.wait(lambda: f'frame "{FRAME}"' in send('observe ' + self.tab), 'the game does not load')
        self.frame = done(f'frame {self.tab} {FRAME}')[0].split()[1]

    def wait(self, ready, why, tries=80):
        for _ in range(tries):
            if ready():
                return
            time.sleep(.25)
        raise Stop(why)

    def picture(self):
        picture = self.image.open(done('picture ' + self.tab)[0].split(' ', 3)[3]).convert('RGB')
        if picture.size != (self.size or picture.size):
            raise Stop('the window changed its size')
        return picture

    def shows(self, picture, names):
        """Whether each stored piece of the game's own writing is at its place, give or take one pixel."""
        def found(name, at):
            stored = self.image.open(os.path.join(HERE, name)).convert('RGB')
            for right in (0, -.5, .5, -1, 1):
                for down in (0, -.5, .5, -1, 1):
                    x, y = at[0] + right, at[1] + down
                    box = (*scaled(self.place, (x, y)), *scaled(self.place, (x + stored.width, y + stored.height)))
                    part = picture.resize(stored.size, self.image.Resampling.BOX, box)
                    if alike(stored.tobytes(), part.tobytes()) >= ALIKE:
                        return True
            return False
        return all(found(name, at) for name, at in names.items())

    def ready(self):
        try:
            picture = self.picture()
        except Stop as reason:
            if str(reason).endswith(' READ_INSTEAD'):
                return False  # The game is still loading: nothing is drawn yet.
            raise
        self.size, self.place = picture.size, area(picture.size, picture.getpixel)
        return self.place is not None and self.shows(picture, PLAY_FREE)

    def start(self):
        self.wait(self.ready, 'no PLAY FREE button where it should be')
        self.listed = entries(self.tab)
        (x, y), = PLAY_FREE.values()
        x, y = scaled(self.place, (x + 41, y + 9))
        done(f'point {self.frame} {int(x)} {int(y)}')
        time.sleep(.6)

    def look(self):
        for _ in range(12):
            picture = self.picture()
            if self.shows(picture, HEADER):
                def pixel(at):
                    x, y = scaled(self.place, at)
                    if not (0 <= x < picture.size[0] and 0 <= y < picture.size[1]):
                        raise Stop('the board does not fit into the picture')
                    return picture.getpixel((int(x), int(y)))
                board = read(pixel)
                parts = split(board) if board else None
                if parts:
                    return parts[0], parts[1], next_shape(pixel)
            time.sleep(.12)
        raise Stop('the free puzzle is no longer on the screen')

    def key(self, name):
        done(f'key {self.frame} {name}')

    def move(self):
        piece, pile, following = self.look()
        board = pile
        left, wanted = choose(board, normal(piece), following)
        for _ in range(6):
            missing, across = turns(normal(piece), wanted), left - min(c for _, c in piece)
            if board != pile or missing is None:
                return  # Another piece already: choose again.
            if not missing and not across:
                self.key('Space')
                self.pieces += 1
                return
            for _ in range(missing):
                self.key('ArrowUp')
            if not missing:
                for _ in range(abs(across)):
                    self.key('ArrowRight' if across > 0 else 'ArrowLeft')
            piece, board, _ = self.look()
        raise Stop('the piece does not follow the keys')

    def play(self, limit=90):
        end = time.time() + limit
        while time.time() < end:
            self.move()
            if self.pieces % 3 == 0 and entries(self.tab) - self.listed:
                raise Stop('a new entry of this game is in the public list of transactions')
            time.sleep(.25)
        raise Stop('time is up')


if __name__ == '__main__':
    game = None
    try:
        game = Game()
        game.start()
        game.play()
    except Stop as reason:
        print(f'STOPPED {reason}; pieces placed: {game.pieces if game else 0}')
        sys.exit(0 if game and game.pieces else 1)
