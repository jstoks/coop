# coop

Short for co-operate. Heavy commands on one machine get in line instead of all
running at once.

```sh
coop mix test          # wait until nothing else is running, then go alone
coop -n 3 mix test     # share: with 10 slots, up to three of these at once
coop -p 2 mix test     # share: take half the slots, however many there are
coop --status          # who's running, who's waiting
```

There's a fixed number of slots. A command waits, first come, first served, until
the ones it asks for are free. Without `-n` or `-p` it asks for all of them.

`-p N` takes 1/N of the slots, rounded down but at least one, so N such commands
fit at once when there are N slots or more. It's always a part of the total, also
inside another coop.

What a slot means is up to each script. coop doesn't limit the CPU a command
uses, and it only knows about commands that are run through it.

## Install

One file, for macOS or Linux. It needs Bash 3.2 or later, so the one macOS ships
is enough.

```sh
ln -s "$PWD/coop" ~/.local/bin/coop
```

The number of slots is the number of cores, unless you set another:

```sh
mkdir -p ~/.config/coop && echo 8 > ~/.config/coop/slots
```

## In scripts

The command gets `COOP_SLOTS` (how many slots it has) and `COOP_TOTAL` (how many
there are), to turn into whatever it needs:

```sh
coop -n 3 sh -c 'make -j "$COOP_SLOTS"'
```

A `coop` inside a command that already has slots runs at once on those, even when
it asks for more, since waiting for more while holding some could deadlock. Two
nested ones started side by side share the same slots.

To use coop only where it's installed:

```sh
coop=$(command -v coop) || coop=
${coop:+"$coop" -n 3} mix test
```

## Good to know

- coop becomes the command (`exec`), so the exit code, signals, input and output
  are the command's own.
- A command's slots are free when that process ends, even if it's killed. What it
  left in the background no longer counts.
- A command waiting for many slots holds up the smaller ones behind it, so that it
  gets its turn.
- When coop can't keep its line (an unwritable folder, say), it warns and runs the
  command anyway.
- Don't run a dev server through it: it would hold its slots all day.

## Tests

```sh
bats --jobs 8 test
```

They need [bats](https://github.com/bats-core/bats-core), and GNU parallel for
`--jobs`. `COOP=path` tests another copy.
