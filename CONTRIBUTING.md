# Contributing to spinel-pg

spinel-pg is a plain-Ruby PostgreSQL client compiled by Spinel. It tracks libpq 18 as its reference, fails closed, and tests PostgreSQL 18 first and 17 alongside it.

## Setup

1. **Spinel master** (from source; needs `cc`, `make`, `curl`):
   ```sh
   git clone https://github.com/matz/spinel && cd spinel
   make deps && make
   export PATH="$PWD/bin:$PATH"   # or: sudo make install
   spin --version
   ```
2. **PostgreSQL 18 and 17**:
   - macOS (Homebrew): `brew install postgresql@18 postgresql@17`. Both are keg-only, at `/opt/homebrew/opt/postgresql@18/bin` and `/opt/homebrew/opt/postgresql@17/bin` (`/usr/local/opt/...` on Intel).
   - Debian/Ubuntu: install `postgresql-18` and `postgresql-17` from PGDG (`apt.postgresql.org`), binaries at `/usr/lib/postgresql/<ver>/bin`.
   Put one server's `bin` directory first on `PATH` before `spin test`:
   ```sh
   export PATH="/opt/homebrew/opt/postgresql@18/bin:$PATH"
   ```
3. **CRuby 4.0.x** (e.g. `rbenv` or `mise`):
   Ensure `ruby -v` is CRuby 4.0.x. On macOS, do not leave `/usr/bin/ruby` first on `PATH`; `spin test` calls `ruby` from `PATH` for parity checks.

## Running the tests

From the `spinel-pg` checkout:

```sh
spin test                       # full suite (or pass test/<file>.rb)
./script/matrix                 # PG 18 + PG 17 + CRuby parity Markdown table
./script/matrix --versions 18   # run one PostgreSQL major version
```

- **Dual-runtime parity lanes** (tests without `.expected`) compile with Spinel and run under `ruby`; outputs must match. `script/matrix` also checks all non-live tests under CRuby default and `--enable-frozen-string-literal` (do not run `live_*` tests under CRuby; they use Spinel FFI).
- **Live lanes** (`test/live_*_test.rb`, with `.expected` snapshots) initdb throwaway clusters under `/tmp/spinel-pg-*`, bind localhost ports `16450`–`16463` (keeping `16459` closed) and Unix sockets, and tear them down. They need `initdb`, `pg_ctl`, and `postgres` on `PATH`, cannot run as `root`, and must not run concurrently. `(cached)` only reuses the compiled binary; the test still runs.
- `script/matrix` honors `PG18_BIN`, `PG17_BIN`, `PG_VERSIONS`, `SPIN`, and `RUBY`, and clears ambient `PG*` variables.

## Comparing against libpq and the pg gem

Install the `pg` gem (precompiled gems bundle libpq 18; check `ruby -rpg -e 'p PG.library_version'` is `>= 180000`, or compile against system libpq 18 with `gem install pg --platform=ruby -- --with-pg-config=/path/to/pg_config`).

Oracle helpers live in `test/support/` (`error_cases.rb`, `cmd_tuples_cases.rb`, and any `*_oracle.rb` scripts). Run them under CRuby **without `-I.`** so `require "pg"` loads the gem instead of `./pg.rb`, against a throwaway UTF-8/C-locale database (`initdb -E UTF8 --locale=C`):

```sh
(
  dir=$(mktemp -d /tmp/spinel-pg.XXXXXX) || exit 1
  launched= started=
  cleanup() {
    if [ -n "$started" ]; then
      pg_ctl -D "$dir/data" stop -m fast >/dev/null 2>&1
    elif [ -n "$launched" ]; then
      echo "the server didn't report ready and may still be starting; keeping $dir" >&2
      return
    fi
    if pg_ctl -D "$dir/data" status >/dev/null 2>&1; then
      echo "the server is still running; keeping $dir" >&2
    else
      rm -rf "$dir"
    fi
  }
  trap cleanup EXIT
  for v in $(env | sed -n 's/^\(PG[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
  initdb -D "$dir/data" -E UTF8 --locale=C -U spinel_test >/dev/null &&
    launched=1 &&
    pg_ctl -D "$dir/data" -o "-c listen_addresses='' -p 16465 -k '$dir'" -l "$dir/server.log" -w start &&
    started=1 &&
    PGHOST="$dir" ruby -rpg -r./test/support/error_cases -e \
      'c = PG.connect(port: 16465, dbname: "postgres", user: "spinel_test"); run_live_errors(c, true)'
)
```

The server listens only on a unix socket inside a fresh private directory under `/tmp`, so no other local user can reach it. `pg_ctl` passes `-o` through the shell, and a name made from that template never needs quoting there; a `TMPDIR` holding an apostrophe would break it. Every inherited `PG*` variable is cleared first, so a `PGSERVICE` or `PGHOSTADDR` can't send the oracle's SQL to another server. The subshell's exit trap stops the server whether or not the comparison passed, also under `set -e`. It removes the directory only once no server runs in it, keeps it when the server never reported ready, and says so either time.

## Pull requests

Every PR needs:

- a live test against real PostgreSQL (with updated `.expected` snapshot) for user-visible behavior;
- CRuby 4.0.x parity on non-live tests (default and `--enable-frozen-string-literal`);
- a comparison against libpq 18 or the pg gem, where the behavior has one;
- the README progress tracker row updated;
- plain Ruby only — no new C (fix Spinel gaps in `matz/spinel` first and link that PR);
- fail-closed behavior for unsupported options.

## Reporting a difference from libpq

Use the **Differs from libpq or the pg gem** issue template with the minimal input, both outputs (spinel-pg and libpq / `pg`), PostgreSQL version, libpq / `pg` version, and `spin --version`.
