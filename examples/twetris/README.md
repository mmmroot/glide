# Twetris player

Plays the free puzzle of [Twetris](https://twetch.com/g/twetris) in a background tab of your own Chrome, through [Glide's kept session](../../mac/README.md). Glide takes the pictures and sends the keys; `play.py` reads the pictures and chooses the moves. On 22 December 2026 it cleared Level 1 in 21 of 34 moves and Level 2 in 24 of 38, with another application in front.

## Run

```bash
build/glide-chrome serve
```

Wait for `READY`, then in another terminal, from the root of the repository:

```bash
python3 examples/twetris/play.py
```

It needs Python 3 with Pillow. `GLIDE` names another `glide-chrome` program. It opens its own tab, plays for at most 90 seconds, prints why it stopped and leaves the tab open; `quit` through `glide-chrome send` closes it.

## What it does not do

- **Pay.** It clicks one button, PLAY FREE, and only while that place looks like the stored picture of it. Before each move it checks the free puzzle's own header (`MOVES LEFT`, `PUZZLE GOAL`). When a level ends, a dialog covers the board, with a paid game among its choices; the player stops there and presses nothing. It also stops when a new Twetris entry, anyone's, appears in the site's public list of transactions. It cannot see a wallet's balance.
- **Cope with a new look.** It finds the game and its scale on the start screen, so the size of the window does not matter, but it stops when that size changes during the game, and when the site changes the look of the game. Tried with page areas of 1920 by 793 and 2560 by 1146 pixels.

A look and the keys after it are not one step: between them the game goes on for a fraction of a second.

`python3 examples/twetris/test_play.py` checks the reading and the choice of moves offline; `scripts/precheck.sh` runs it.
