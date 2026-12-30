# gonzo

An experiment to build a `localhost`-only implementation of the RBE API. This is
intended to serve a CAS and ActionCache so that you can use it even if you don't
have servers for remote execution available.

Another goal is to use [`gha-action`][gha-action] to interface with GHA caches
on GitHub so you can get a transparent RBE cache for free.

## Run it

```bash
buck2 run //src/gonzo --
```

It listens on `127.0.0.1:8980` (Buildbarn's port; 8080 is too often
taken by something else). The store defaults to `gonzo/store` under `$XDG_CACHE_HOME` (usually
`~/.cache/gonzo/store`), so every checkout on the machine shares it; pass
`--store` for another location, or `--store memory` for a throwaway one.

[gha-action]: https://github.com/DeterminateSystems/magic-nix-cache/tree/main/gha-cache

### The `node:` store

`--store node:PATH` keeps the store another way, meant for machines that
execute actions. Blobs are whole files under `PATH`, written once: the
daemon's own worker lays out inputs from them by reflink, and its outputs
are renamed into them, so `PATH` should be on a filesystem with reflinks
(btrfs, XFS). Files that have been there for ten minutes
(`--pack-after-secs`) are packed together into `PATH/cold`, and dropped
once there are more than 100 GiB of them (`--hot-gib`). Packs are not
deleted yet, whatever is in them has expired or not, so `PATH` only grows.

It shares nothing with the other kind of store, and one of each can be
served at once, on different ports:

```bash
buck2 run //src/gonzo -- serve --store node:$HOME/.cache/gonzo/node --address 127.0.0.1:8981
```

Other machines can share such a store, and execute its actions, with a
store of their own files:

```bash
buck2 run //src/gonzo -- join acid-bunny-crown-dwarf-ivory-swamp
```

The code is the daemon's (`gonzo --store node:PATH code`), or its ticket, as
for workers below. A machine that joins keeps what its actions make under
`~/.cache/gonzo/node` (`--dir`), on a filesystem with reflinks if it can,
and tells the daemon only that it has it; the daemon and the other machines
read it from there, compressed on the way. All of them have to run the same
version of gonzo. What has been there for a minute (`--pack-after-secs`)
is packed and sent to the daemon, and so is everything else as the machine
stops. If it disappears instead, results whose files only it had are run
again. The daemon has the only index and all the packs, so nothing works
without it, and the other machines wait for it to return.

A machine that has joined does not serve Buck itself: point Buck at the
daemon. `gonzo-worker` can join either kind of store, but sends the daemon
all that it makes at once.

## Execute actions

The daemon also executes actions: it runs a worker for its own machine (one
slot per CPU; `--local-worker-slots` to change it), and other machines can
join it as workers over [iroh](https://www.iroh.computer), from anywhere.
An action goes to another machine only if the daemon's own is full or cannot
run it, and then to the one connected longest:

```bash
# on the daemon's machine: it prints its join code as it starts
buck2 run //src/gonzo -- serve
buck2 run //src/gonzo -- code      # prints it again

# on another machine
buck2 run //src/gonzo/worker/bin:gonzo-worker -- --join acid-bunny-crown-dwarf-ivory-swamp
```

The join code is six random words, made up the first time the daemon runs
and kept in the store's directory (`mesh/join-code`). The daemon announces
itself under it on the BitTorrent mainline DHT, where workers find it. What
the DHT sees is derived from the code through Argon2id, so the code cannot
be found by trying codes against it. Where the DHT cannot be reached,
`gonzo ticket` prints a ticket, which carries the daemon's addresses
instead (`--remote-workers ticket` to accept tickets alone, `off` to accept
no remote workers).

The code and the ticket are credentials: whoever holds one can join as a
worker, and the daemon caches what its workers report. Removing
`mesh/join-code` from the store's directory, and restarting, makes up a new
code; removing `mesh/join-key` revokes every ticket. See
[notes/execution.md](notes/execution.md) for the design.
