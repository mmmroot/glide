"""Checks the reading of pictures and the choice of moves. Needs neither Glide, a browser nor Pillow."""
import play


def board(*rows):
    lines = ['.' * 10] * (20 - len(rows)) + list(rows)
    return [[int(mark == '#') for mark in line] for line in lines]


def drawn(cells, over=None):
    """A picture of a board: bright blocks, dark ground, `over` for places that something else covers."""
    def pixel(at):
        row, column = int((at[1] - play.TOP) / play.CELL), int((at[0] - play.LEFT) / play.CELL)
        return (over or {}).get((row, column), (75, 125, 250) if cells[row][column] else (10, 20, 60))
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
well = board(*['#########.'] * 4)
assert play.choose(well, play.shape('I')) == (1, 9, play.turned(play.shape('I')))
cleared = [d for d in play.drops(well, play.shape('I')) if d[4] == 4]
assert len(cleared) == 1 and cleared[0][3] == board()

# No room at all stops the game instead of guessing.
try:
    play.choose([[1] * 9 + [0] for _ in range(20)], play.shape('O'))
    raise SystemExit('a full board was played')
except play.Stop:
    pass

print('Twetris player passed')
