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

HERE = os.path.dirname(os.path.abspath(__file__))
GLIDE = os.environ.get('GLIDE', os.path.join(HERE, '..', '..', 'build', 'glide-chrome'))
PAGE, FRAME = 'https://twetch.com/g/twetris', 'https://play.twetch.com/'

# Places in the tab's picture. They hold for one size of the page area only; with another the script does not start.
SIZE = (1920, 793)
PLAY_FREE = (737, 621)
HEADER = {'moves-left.png': (746, 158), 'puzzle-goal.png': (875, 117)}
LEFT, TOP, CELL = 763.5, 190.5, 28.9
NEXT = (1005, 136, 1080, 172)
ROWS, COLUMNS = 20, 10

COLOURS = {'I': (40, 210, 230), 'O': (250, 215, 30), 'T': (200, 80, 235), 'S': (80, 210, 20), 'Z': (250, 75, 105),
           'J': (75, 125, 250), 'L': (250, 145, 20)}
SHAPES = {'I': ['####'], 'O': ['##', '##'], 'T': ['.#.', '###'], 'S': ['.##', '##.'], 'Z': ['##.', '.##'],
          'J': ['#..', '###'], 'L': ['..#', '###']}


class Stop(Exception):
    pass


# --- Reading a picture. `pixel` answers the colour at a place.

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
    """Every way to drop the piece: turns, left column, the turned piece, the board after it, full lines."""
    seen = set()
    for turns in range(4):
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
                yield turns, left, piece, [[0] * COLUMNS for _ in range(lines)] + kept, lines
        piece = turned(piece)


def score(board, lines):
    heights = [next((ROWS - r for r in range(ROWS) if board[r][c]), 0) for c in range(COLUMNS)]
    holes = sum(not board[r][c] for c in range(COLUMNS) for r in range(ROWS - heights[c], ROWS))
    uneven = sum(abs(a - b) for a, b in zip(heights, heights[1:]))
    return .76 * lines - .51 * sum(heights) - 1.2 * holes - .18 * uneven - (50 if max(heights) > 15 else 0)


def choose(board, piece, following=None):
    """The turns, left column and turned piece of the best drop, looking one piece ahead."""
    def worth(drop):
        later = max((score(d[3], d[4]) for d in drops(drop[3], following)), default=-99) if following else 0
        return score(drop[3], drop[4]) + later
    best = max(drops(board, piece), key=worth, default=None)
    if best is None:
        raise Stop('no room for the piece')
    return best[:3]


# --- Playing, through Glide's kept session.

def send(line):
    return subprocess.run([GLIDE, 'send'], input=line + '\n', capture_output=True, text=True, timeout=30).stdout.splitlines()


def done(line):
    reply = send(line)
    if not reply or not reply[-1].endswith(' OK'):
        raise Stop(f'{line.split()[0]}: {reply[-1] if reply else "no reply"}')
    return reply


class Game:
    def __init__(self):
        from PIL import Image, ImageChops, ImageStat
        self.image, self.chops, self.stat = Image, ImageChops, ImageStat
        self.pieces = 0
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
        if picture.size != SIZE:
            raise Stop(f'the page area is {picture.size[0]}x{picture.size[1]}, not {SIZE[0]}x{SIZE[1]}')
        return picture

    def shows(self, picture, name, at, limit):
        stored = self.image.open(os.path.join(HERE, name)).convert('RGB')
        part = picture.crop((*at, at[0] + stored.width, at[1] + stored.height))
        return max(self.stat.Stat(self.chops.difference(stored, part)).mean) < limit

    def entries(self):
        """How many entries of this game the site's public list of transactions shows."""
        return sum(bool(re.match(r'\[\d+\] link "\d\d:\d\d game .* to .*twetris', line, re.I))
                   for line in send('observe ' + self.tab))

    def start(self):
        self.wait(lambda: self.shows(self.picture(), 'play-free.png', PLAY_FREE, 4), 'no PLAY FREE button where it was')
        self.listed = self.entries()
        done(f'point {self.frame} {PLAY_FREE[0] + 81} {PLAY_FREE[1] + 24}')
        time.sleep(.6)

    def look(self):
        for _ in range(12):
            picture = self.picture()
            if all(self.shows(picture, name, at, 6) for name, at in HEADER.items()):
                board = read(picture.getpixel)
                parts = split(board) if board else None
                if parts:
                    return parts[0], parts[1], next_shape(picture.getpixel)
            time.sleep(.12)
        raise Stop('the free puzzle is no longer on the screen')

    def key(self, name):
        done(f'key {self.frame} {name}')

    def move(self):
        piece, board, following = self.look()
        first = normal(piece)
        turns, left, wanted = choose(board, first, following)
        for _ in range(turns):
            self.key('ArrowUp')
        for _ in range(4):
            piece, now, _ = self.look()
            if normal(piece) != wanted:
                if normal(piece) == first:
                    self.key('ArrowUp')
                continue
            across = left - min(c for _, c in piece)
            if across == 0:
                if now == board:
                    self.key('Space')
                    self.pieces += 1
                return
            for _ in range(abs(across)):
                self.key('ArrowRight' if across > 0 else 'ArrowLeft')
        raise Stop('the piece does not follow the keys')

    def play(self, limit=90):
        end = time.time() + limit
        while time.time() < end:
            self.move()
            if self.pieces % 3 == 0 and self.entries() > self.listed:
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
