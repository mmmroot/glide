"""Checks the reading of pictures and the choice of moves. Needs neither Glide, a browser nor Pillow."""
import play


def board(*rows):
    lines = ['.' * 10] * (20 - len(rows)) + list(rows)
    return [[int(mark == '#') for mark in line] for line in lines]


def drawn(cells, over=None):
    """A picture of a board: bright blocks, dark ground, `over` for places that something else covers."""
    def pixel(at):
        row, column = int((at[1] - play.TOP) / play.CELL), int((at[0] - play.LEFT) / play.CELL)
        inside = 0 <= row < 20 and 0 <= column < 10
        return (over or {}).get((row, column), (75, 125, 250) if inside and cells[row][column] else (10, 20, 60))
    return pixel


falling = board('...##.....', '...##.....', '..........', '..........', '#########.')
assert play.read(drawn(falling)) == falling
# The shadow of the piece is dim and does not count; a block that fades makes the picture unusable.
assert play.read(drawn(falling, {(10, 3): (60, 70, 90)})) == falling
assert play.read(drawn(falling, {(10, 3): (150, 60, 60)})) is None

piece, rest = play.split(falling)
assert play.normal(piece) == play.shape('O') and rest == board('#########.')
# A piece that touches the pile cannot be told apart from it, and an empty board has none.
assert play.split(board('...##.....', '...##.....', '#########.')) is None
assert play.split(board()) is None

for name in play.SHAPES:
    one = play.shape(name)
    assert len(one) == 4 and play.turned(play.turned(play.turned(play.turned(one)))) == one
    assert play.next_shape(lambda at: play.COLOURS[name]) == one
assert play.next_shape(lambda at: (10, 20, 60)) is None
assert play.turned(play.shape('I')) == frozenset({(0, 0), (1, 0), (2, 0), (3, 0)})

# Each piece has its own number of different drops on an empty board.
assert {n: len(list(play.drops(board(), play.shape(n)))) for n in play.SHAPES} == \
    {'I': 17, 'O': 9, 'T': 34, 'S': 17, 'Z': 17, 'J': 34, 'L': 34}

# The upright bar goes into the well and clears four lines.
bar, upright = play.shape('I'), play.turned(play.shape('I'))
well = board(*['#########.'] * 4)
assert play.choose(well, bar) == (9, upright) and play.turns(bar, upright) == 1
cleared = [d for d in play.drops(well, bar) if d[0] == 4]
assert len(cleared) == 1 and cleared[0][3] == board()
assert play.turns(play.shape('J'), play.shape('J')) == 0 and play.turns(play.shape('J'), play.shape('L')) is None
assert play.turns(play.turned(play.shape('T')), play.shape('T')) == 3

# With the next piece known, a drop that leaves it no room is not taken while another leaves some, however bad.
tight = [[int(mark == '#') for mark in line] for line in (
    '..........', '.##.##..#.', '###.##.###', '.#...#####', '..##...#..', '##..#.#.#.', '.#####.#.#', '..########',
    '.##...##.#', '.######.##', '#.##..#..#', '##.#..#.##', '.####..##.', '#####.....', '#...##.###', '######.#..',
    '...#.#...#', '#.##.#####', '..###.###.', '##...#####')]
left, wanted = play.choose(tight, play.shape('T'), play.shape('Z'))
taken = next(d for d in play.drops(tight, play.shape('T')) if d[1:3] == (left, wanted))
assert list(play.drops(taken[3], play.shape('Z')))

# If no drop leaves the next piece room, the piece is still dropped where it fits.
narrow = [[int(mark == '#') for mark in line] for line in ['...#######'] * 2 + ['#.########'] * 18]
assert not any(list(play.drops(d[3], play.shape('O'))) for d in play.drops(narrow, play.shape('O')))
assert play.choose(narrow, play.shape('O'), play.shape('O'))[1] == play.shape('O')

# No room at all stops the game instead of guessing.
try:
    play.choose([[1] * 9 + [0] for _ in range(20)], play.shape('O'))
    raise SystemExit('a full board was played')
except play.Stop:
    pass

# The game is found by its colour between the page's black, below a brighter banner, also with a thin line across.
def page(at):
    x, y = at
    if not 300 <= x < 900 or y >= 780:
        return 0, 0, 0
    return (10, 80, 250) if y < 101 or y == 180 else (15, 25, 85)


assert play.area((1200, 793), page) == (600, 101, 679)
assert play.area((1200, 793), lambda at: (0, 0, 0)) is None
assert play.scaled((907, 101, 684), (777, 629)) == (777, 629)
assert play.scaled((1000, 0, 1368), (917, 151)) == (1020, 100)

# Lines of up to five pixels do not end the game, six do; a picture too low to hold it has none.
def lined(thick):
    return lambda at: (10, 80, 250) if 300 <= at[0] < 900 and 176 <= at[1] < 176 + thick else page(at)


assert play.area((1200, 793), lined(5)) == (600, 101, 679)
assert play.area((1200, 793), lined(6))[1] == 182
assert play.area((1200, 20), lambda at: page(at) if at[1] >= 0 else 1 / 0) is None

writing = [20, 60, 200, 60, 20, 200]
assert play.alike(writing, writing) > .99 and play.alike(writing, [n + 5 for n in writing]) > .99
assert play.alike(writing, [200, 60, 20, 60, 200, 20]) < .5
# The same writing under something dark or pale does not count, nor does a place of one colour.
assert play.alike(writing, [n * .7 for n in writing]) == 0 and play.alike(writing, [n * .2 for n in writing]) == 0
assert play.alike(writing, [n + 20 for n in writing]) == 0
middle = sum(writing) / len(writing)
assert play.alike(writing, [middle + (n - middle) * .5 for n in writing]) == 0
assert play.alike(writing, [middle + (n - middle) * 1.5 for n in writing]) == 0
assert play.alike(writing, [93] * 6) == 0 and play.alike([93] * 6, writing) == 0

# Replies of Glide. Whatever is not OK stops the player, also while it reads the list of transactions.
replies = []
play.send = lambda line: replies
listed = '[%d] link "15:06 game Someone @1 to Drop · Twetris"'
replies[:] = [listed % 7, '[8] link "15:06 game Someone @1 to Input · Another"', 'text "twetris"', 'DONE 1 OK']
before = play.entries('h1')
assert sum(before.values()) == 1
# The number of a line is not part of the entry; the same number of entries can still hold a new one.
replies[:] = [listed % 9, 'DONE 2 OK']
assert not play.entries('h1') - before
# Nor is its state.
replies[:] = [listed % 7 + ' focused', 'DONE 2 OK']
assert play.entries('h1') == before
replies[:] = [listed.replace('15:06', '15:07') % 7, 'DONE 3 OK']
assert play.entries('h1') - before
replies[:] = [listed % 7, listed % 8, 'DONE 3 OK']  # The same entry a second time is a new one.
assert sum((play.entries('h1') - before).values()) == 1
for bad in ([], ['DONE 4 INCOMPLETE'], ['DONE 5 LEFT_SITE'], ['NO_SESSION']):
    replies[:] = bad
    try:
        play.entries('h1')
        raise SystemExit(f'{bad} did not stop the player')
    except play.Stop:
        pass


class Pretend(play.Game):
    """A game without a browser. `lost` are the numbers of key presses that do not arrive."""
    def __init__(self, name, pile, lost=(), swap=None):
        self.piece, self.left, self.pile, self.lost, self.swap = play.shape(name), 3, pile, lost, swap
        self.pieces, self.keys = 0, []

    def look(self):
        if self.swap and self.keys:
            return {(r, c + 3) for r, c in play.shape(self.swap)}, board('##########'), None
        return {(r, c + self.left) for r, c in self.piece}, self.pile, None

    def key(self, name):
        self.keys.append(name)
        if len(self.keys) in self.lost:
            return
        if name == 'ArrowUp':
            self.piece = play.turned(self.piece)
        self.left += {'ArrowLeft': -1, 'ArrowRight': 1}.get(name, 0)


for lost in ((), (1,), (3, 4)):
    game = Pretend('I', well, lost)
    game.move()
    assert game.pieces == 1 and game.keys[-1] == 'Space' and game.keys.count('Space') == 1
    assert (game.left, game.piece) == (9, upright)
# A piece that never follows is not dropped, and neither is another one that took its place meanwhile.
game = Pretend('I', well, range(1, 100))
try:
    game.move()
    raise SystemExit('a piece in the wrong place was dropped')
except play.Stop:
    assert 'Space' not in game.keys
game = Pretend('I', well, swap='O')
game.move()
assert 'Space' not in game.keys and game.pieces == 0



class Picture:
    def __init__(self, size, pixel):
        self.size, self.getpixel = size, pixel


class Seen(play.Game):
    """A game whose pictures are given and whose writing is there or not."""
    def __init__(self, picture, there=True, place=(907, 101, 684)):
        self.given, self.there, self.place, self.size = picture, there, place, None

    def picture(self):
        return self.given

    def shows(self, picture, names):
        return self.there


play.time = type('Clock', (), {'sleep': staticmethod(lambda seconds: None)})
seen = Seen(Picture((1920, 793), drawn(falling))).look()
assert play.normal(seen[0]) == play.shape('O') and seen[1] == board('#########.')
# Without the free puzzle's header, or with a board that does not fit into the picture, nothing is read.
for picture, there in ((Picture((1920, 793), drawn(falling)), False), (Picture((900, 793), drawn(falling)), True)):
    try:
        Seen(picture, there).look()
        raise SystemExit('a board was read where there is none')
    except play.Stop:
        pass
start = Seen(Picture((1200, 793), page))
assert start.ready() and start.place == (600, 101, 679)
assert not Seen(Picture((1200, 793), page), there=False).ready()
assert not Seen(Picture((1200, 793), lambda at: (0, 0, 0))).ready()

print('Twetris player passed')
