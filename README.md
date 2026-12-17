# pg (spinel-pg)

**A PostgreSQL client in plain Ruby that [Spinel](https://github.com/matz/spinel) compiles to native code. It links no libpq.**

Spinel compiles Ruby ahead of time. Its programs can't load the `pg` gem's compiled CRuby extension. A stack can bind libpq through FFI instead, as Snails 1.5 and Tep 0.12 do. spinel-pg speaks PostgreSQL's wire protocol in Ruby, so the binary needs no C client library at all. The goal is one production-grade driver that every Ruby stack on Spinel can share.

**What works today, on main:**
- It connects over TCP or a unix socket. Unix sockets, `cmd_tuples`, `cmd_status` and `PG.parse_conninfo` are on main, but not in the v0.2.0 tag.
- There is no TLS yet. Use a local TLS proxy for a service that requires it.
- `PG.connect` takes positional arguments, a URI, a conninfo string, a Hash or keywords. Results come back as text.
- The unit tests also run on CRuby, and both runtimes must print the same.

## Install

Run `spin add pg --git https://github.com/roundhouse-rb/spinel-pg` to use main. It records the commit it resolves in `spin.lock`, so later builds stay on that commit. To move to a newer main, run `spin remove pg`, then the same `spin add`. To pin the last tag instead, put this in `spin.toml`:

```toml
[dependencies]
pg = { git = "https://github.com/roundhouse-rb/spinel-pg", ref = "v0.2.0" }
```

The five-argument form below works on both main and v0.2.0. Connection strings, `server_version` and `parameter_status` need main.

```ruby
require "pg"

conn = PG.connect("127.0.0.1", 5432, "app", "app", "secret")
conn.exec("SELECT 1").getvalue(0, 0)   # => "1"
```

See [Usage](#usage) for queries and results on main.

## Progress

**Toward production: 19 shipped, 0 in review, 4 next, 9 planned, 2 not planned.**

Updated 2026-12-16, with main at [`b6703be5`](https://github.com/roundhouse-rb/spinel-pg/commit/b6703be5a9037379714cc2ed6076a1ca5abb9502). If your PR changes a row, update it here too.

- **Shipped** means merged to main. Roundhouse still pins the last tag, [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) (Oct 17), in the Spinel apps it generates for PostgreSQL.
- **Since v0.2.0**
  - The client raises `PG::ConnectionBad` on queries after connection loss ([#11](https://github.com/roundhouse-rb/spinel-pg/pull/11)), connects over unix sockets ([#13](https://github.com/roundhouse-rb/spinel-pg/pull/13)) and closes the socket on failed startup ([#15](https://github.com/roundhouse-rb/spinel-pg/pull/15)). It keeps passwords out of `inspect` and `pp` ([#21](https://github.com/roundhouse-rb/spinel-pg/pull/21)) and refuses an early `AuthenticationOk` during SCRAM ([#29](https://github.com/roundhouse-rb/spinel-pg/pull/29)).
  - `PG.parse_conninfo` reads connection strings ([#24](https://github.com/roundhouse-rb/spinel-pg/pull/24)). `PG.connect` accepts them and sends startup options ([#26](https://github.com/roundhouse-rb/spinel-pg/pull/26)). Connections report `server_version` and `parameter_status` ([#30](https://github.com/roundhouse-rb/spinel-pg/pull/30)).
  - `PG.connect` honors `PGREQUIRESSL` when neither the arguments nor `PGSSLMODE` set `sslmode`, even with five positional arguments ([#35](https://github.com/roundhouse-rb/spinel-pg/pull/35)). For keywords and a trailing Hash mixed with a connection string, `PG.connect` resolves `sslmode` and `requiressl` in pg's order ([#36](https://github.com/roundhouse-rb/spinel-pg/issues/36)). Keywords with any String key keep argument order.
  - Results check `getvalue` indexes ([#14](https://github.com/roundhouse-rb/spinel-pg/pull/14)), report command status and row counts ([#22](https://github.com/roundhouse-rb/spinel-pg/pull/22)) and decode rows in one pass ([#27](https://github.com/roundhouse-rb/spinel-pg/pull/27)). Client-streaming `COPY` raises an error ([#23](https://github.com/roundhouse-rb/spinel-pg/pull/23)).
  - Tests cover overlapping waits ([#12](https://github.com/roundhouse-rb/spinel-pg/pull/12)) and split the `MERGE` cases by server version ([#28](https://github.com/roundhouse-rb/spinel-pg/pull/28)). We added this tracker and a contributor guide ([#25](https://github.com/roundhouse-rb/spinel-pg/pull/25)) and documented how to repeat the comparison helpers ([#31](https://github.com/roundhouse-rb/spinel-pg/pull/31)).
- **Tested on** PostgreSQL 18.3, 19.0 and 17.11 with Spinel [`d1a8ac1fa5`](https://github.com/matz/spinel/commit/d1a8ac1fa530308edfced499f4556adccb4420fa) and spinel-pg `b6703be5` on 2026-12-16. `spin test` passed all 23 test files on each server, with no skips.
- **On CRuby 4.0.7,** all 13 unit files pass with and without frozen string literals. `script/matrix` reports 26 passes.

### Connecting

| Capability | Status | Where |
| --- | --- | --- |
| TCP connections | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Unix sockets, when the host is a directory | Shipped | [#13](https://github.com/roundhouse-rb/spinel-pg/pull/13) |
| Trust, cleartext and SCRAM-SHA-256 auth | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Connection strings: `postgres://` URIs and `key=value`, read as libpq 18 reads them | Shipped | [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) |
| `PG.connect` with a URI, conninfo string, Hash or keywords | Shipped | [#26](https://github.com/roundhouse-rb/spinel-pg/pull/26) |
| Refuse `AuthenticationOk` inside a SCRAM exchange | Shipped | [#29](https://github.com/roundhouse-rb/spinel-pg/pull/29) |
| Stricter SCRAM: refuse what libpq refuses | Next | [Current exchange](pg/scram.rb) |
| TLS: `sslmode` up to `verify-full`, `sslrootcert`, SNI, hostname checks | Next | [Current limits](#connection-strings) |
| TLS extras: channel binding, client certificates, direct negotiation | Planned | [Current limits](#connection-strings) |
| Connect timeout and TCP keepalives | Planned | [Current limits](#connection-strings) |
| MD5 passwords | Not planned | [PostgreSQL 18 deprecates them](https://www.postgresql.org/docs/18/release-18.html) |

### Querying

| Capability | Status | Where |
| --- | --- | --- |
| Simple query, text results | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Extended query: `exec_params`, `prepare`, `exec_prepared`, `close_prepared` | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| Result column type OIDs (`ftype`) | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| Query batches keep the final command's result | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| `cmd_tuples` and `cmd_status`, as the pg gem has them | Shipped | [#22](https://github.com/roundhouse-rb/spinel-pg/pull/22) |
| `server_version` and `parameter_status` | Shipped | [#30](https://github.com/roundhouse-rb/spinel-pg/pull/30) |
| Refuse client-streaming `COPY` and drain the reply | Shipped | [#23](https://github.com/roundhouse-rb/spinel-pg/pull/23) |
| Client-streaming `COPY` (`FROM STDIN`, `TO STDOUT`) | Planned | [Current behavior](#server-errors) |
| Query cancel | Planned | [Cancel keys in #20](https://github.com/roundhouse-rb/spinel-pg/issues/20) |
| `LISTEN` and `NOTIFY` | Planned | [Current limits](#v01-exclusion-ledger) |
| Binary results and typed parameters | Planned | [Current limits](#v01-exclusion-ledger) |
| Single-pass row decoding: faster multi-row reads, fewer allocations | Shipped | [#27](https://github.com/roundhouse-rb/spinel-pg/pull/27) |
| Pipelined prepare and execute | Planned | [#19](https://github.com/roundhouse-rb/spinel-pg/issues/19) |

### Errors and safety

| Capability | Status | Where |
| --- | --- | --- |
| SQLSTATE error classes in the pg gem's hierarchy, with all 18 diagnostic fields | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| A lost connection raises `PG::ConnectionBad` on later queries. Failed startup closes the socket | Shipped | [#11](https://github.com/roundhouse-rb/spinel-pg/pull/11), [#15](https://github.com/roundhouse-rb/spinel-pg/pull/15) |
| Connections keep passwords, nonces and keys out of `inspect`, `pp` and post-startup `Marshal.dump` | Shipped | [#21](https://github.com/roundhouse-rb/spinel-pg/pull/21) |
| `getvalue` with a bad index raises `ArgumentError` | Shipped | [#14](https://github.com/roundhouse-rb/spinel-pg/pull/14) |

### Runtimes

| Capability | Status | Where |
| --- | --- | --- |
| Unit tests run on CRuby too, and must print the same | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Cooperative transports for fiber schedulers | Next | [#18](https://github.com/roundhouse-rb/spinel-pg/issues/18) |
| Sockets and TLS from Spinel's own `socket` and `openssl` libraries | Next | [Current bindings](pg/sock.rb) |
| RBS signatures; `PG::Connection` and `PG::Result` names | Planned | [#20](https://github.com/roundhouse-rb/spinel-pg/issues/20) |
| PostgreSQL 19 in the default test matrix | Planned | [`script/matrix`](script/matrix) |
| Encodings other than UTF-8 | Not planned | [UTF-8 only](#v01-exclusion-ledger). Open an issue if you need another |

## Where it runs

Three Ruby web stacks compile with Spinel today. Each runs the same test app on spinel-pg: Conduit, the [RealWorld](https://github.com/realworld-apps/realworld) publishing API, with articles, comments, tags and favorites.

| Stack | What it is | spinel-pg today |
| --- | --- | --- |
| Spinel Rails | A Rails app that [Roundhouse](https://github.com/roundhouse-rb/roundhouse) lowers to plain Ruby and Spinel compiles | Roundhouse's PostgreSQL runtime uses spinel-pg, and the binary links no libpq. Its generated apps pin v0.2.0, and its CI tests spinel-pg against PostgreSQL 17. |
| [Snails](https://github.com/snails-rb/snails) | Rails-flavored native Ruby | Conduit runs on spinel-pg with no libpq. Snails 1.5 itself ships a libpq adapter over FFI. |
| [Tep](https://github.com/OriPekelman/tep) | Sinatra-flavored native Ruby with cooperative fibers | Conduit runs on spinel-pg with no libpq. Tep 0.12 itself ships `tep/pg.rb` over libpq. |

On spinel-pg, the Snails and Tep builds pass our Conduit acceptance gate on PostgreSQL 17. They also pass 24 reviewer HTTP probes (21 contract, 3 quality) on 17 and 18.4.

## Under load

The same Conduit API on each stack, in requests per second (higher is better):

| Workload | Spinel Rails | Snails | Tep | Rails 8.1 on CRuby |
| --- | ---: | ---: | ---: | ---: |
| `list_anonymous` | 2,571 | 3,468 | 1,524 | 1,608 |
| `list_signed_in` | 2,352 | 3,151 | 1,448 | 1,240 |
| `list_by_tag` | 2,560 | 3,521 | 1,506 | 1,507 |
| `feed` | 2,021 | 3,206 | 1,379 | 1,188 |
| `article` | 4,359 | 10,080 | 4,623 | 2,046 |
| `comments` | 6,319 | 11,436 | 11,836 | 2,582 |
| `tags` | 7,023 | 17,207 | 4,618 | 4,522 |
| `favorite_toggle` | 3,331 | 5,287 | 4,389 | 1,418 |
| `create_article` | 3,236 | 5,647 | 6,942 | 1,403 |
| SQL statements per request (`list_anonymous`, `list_by_tag`) | 4 | 2 | 2 | 4 |
| Memory at idle | 35–37 MB | 47–56 MB | 17–26 MB | 232–272 MB |

- **Conditions:** one machine on Nov 29, 2026, against PostgreSQL 17. Each app was limited to 2 CPUs and 1 GiB, and k6 drove 16 virtual users for 15 seconds per workload. Every run passed its checks.
- **How the numbers were taken:** there were two rounds in reverse order, and each figure is the median of both. Spinel Rails's first round ran while the host was loaded, so its figures are the median of rounds 2 and 3.
- **Configurations:** Spinel Rails ran 4 OS workers and Tep a single worker. Rails ran two Puma workers with the pg gem.
- **What this measures:** whole apps, framework included, not the driver alone.

**Against libpq, the app's JSON rendering accounts for 37–60% of the list-read gap.** A quiet-host rerun held one Spinel Rails build fixed, with the same Roundhouse, Spinel and emitted app, and swapped only spinel-pg. It also ran an October build of the same app on libpq. Requests per second, median of two rounds:

| Workload | spinel-pg `33e58a3` | Row decoding, #27 | October build on libpq |
| --- | ---: | ---: | ---: |
| `list_anonymous` | 2,626 | 2,776 | 5,272 |
| `list_signed_in` | 2,403 | 2,524 | 4,936 |
| `list_by_tag` | 2,639 | 2,753 | 7,160 |
| `feed` | 2,050 | 2,127 | 3,189 |
| `article` | 4,370 | 4,535 | 7,308 |
| `comments` | 6,353 | 6,815 | 13,121 |
| `tags` | 7,003 | 6,972 | 6,411 |

- **The driver's share.** Single-pass row decoding ([#27](https://github.com/roundhouse-rb/spinel-pg/pull/27)) raised throughput by 4–7% on six reads and lowered the app's peak memory. On `tags`, throughput fell by less than 1%.
- **The app's share.** On those six reads, the October build on libpq served 1.6–2.7× the requests of the November build on `33e58a3`, even while sending as many SQL statements or more. On `tags` it served 0.92×. A separate run changed the November build's JSON rendering to use Spinel's C `JSON.generate` and skip unnecessary HTML escaping. That closed 37–60% of the gap on the four list reads. Reads with several SQL statements still trailed the October build. Each connection in the November build prepared cached reads on first use. We didn't run that build with libpq, so the driver's share of the remainder isn't measured.
- **The driver alone.** One program ran the same queries through both drivers on PostgreSQL 18.3. [#27](https://github.com/roundhouse-rb/spinel-pg/pull/27) reported that spinel-pg took 7–12% less time than Tep's libpq shim on a 20-row list and 20–23% less on a 500-row scan.
- **Conditions for the table.** PostgreSQL 17, each app limited to 2 CPUs and 1 GiB, 16 virtual users, and host load under 7. Writes vary too much between rounds to compare.

## Principles

1. **Plain Ruby, in CRuby's spelling.** Spinel compiles the driver and CRuby runs the protocol tests. The repo holds no C of its own. Sockets come from Spinel's runtime today. Moving to its `socket` and `openssl` libraries is next.
2. **libpq is the reference.** When a behavior is in doubt, do what libpq 18 does, and prove it with a test that runs both.
3. **Fail closed.** `PG.connect` rejects `sslmode` values `require`, `verify-ca` and `verify-full` before opening a socket. [Connection strings](#connection-strings) gives examples of settings we accept but don't apply yet.
4. **Fix it where it belongs.** A gap in Spinel gets fixed in Spinel first. Workarounds here are temporary, and [Spinel notes](#spinel-notes) lists them.
5. **Test against real servers.** The live tests start throwaway PostgreSQL servers on private ports.
6. **PostgreSQL 18 first.** We also test 19 and 17. `script/matrix` defaults to 18 and 17. Run `script/matrix --versions 18,19,17` for all three.

## What we've learned

- **Matching libpq means matching its edge cases.** The connection-string parser in [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) agrees with libpq 18.1 on 100 table cases and on 120,000 fuzzed strings. Review found two inputs the parser accepted and libpq refuses, both NUL bytes: one after a bracketed IPv6 host, and one inside a `requiressl` value.
- **Building the driver improves Spinel.** Spinel fixed three problems we ran into here.
  - `String#include?` stopped at NUL bytes ([matz/spinel#1778](https://github.com/matz/spinel/issues/1778)).
  - `sp_crypto` couldn't take binary keys ([#1779](https://github.com/matz/spinel/issues/1779)).
  - A unix-socket read blocked the worker in a threaded program ([#11269](https://github.com/matz/spinel/pull/11269)).

  [Spinel notes](#spinel-notes) lists two workarounds for exception handling on older builds.
- **Real apps find real gaps.** Moving the Snails and Tep builds of Conduit onto spinel-pg led us to file five issues.
  - Connection strings ([#16](https://github.com/roundhouse-rb/spinel-pg/issues/16)), since added in [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) and [#26](https://github.com/roundhouse-rb/spinel-pg/pull/26).
  - `cmd_tuples` ([#17](https://github.com/roundhouse-rb/spinel-pg/issues/17)), since added in [#22](https://github.com/roundhouse-rb/spinel-pg/pull/22).
  - Cooperative transports ([#18](https://github.com/roundhouse-rb/spinel-pg/issues/18)).
  - Faster queries ([#19](https://github.com/roundhouse-rb/spinel-pg/issues/19)). [#27](https://github.com/roundhouse-rb/spinel-pg/pull/27) covers row decoding.
  - RBS signatures, class names and cancel keys ([#20](https://github.com/roundhouse-rb/spinel-pg/issues/20)).

## Get involved

- **Pick a row.** Planned rows are open. Comment on the linked issue, or open one, so work isn't duplicated.
- **Report a difference from libpq or the pg gem.** Use the issue template: the input, both outputs, and the PostgreSQL, libpq and Spinel versions.
- **Run the suite.** [CONTRIBUTING.md](CONTRIBUTING.md) covers setup, `spin test` and `script/matrix`.

Built by [Sam Ruby](https://github.com/rubys), [bunnykong](https://github.com/bunnykong), [aristotelesbr](https://github.com/aristotelesbr), [dchuk](https://github.com/dchuk) and [wtn](https://github.com/wtn). spinel-pg shares its design with [spinel-redis](https://github.com/roundhouse-rb/spinel-redis): pure wire functions, an incremental parser, and a client core over an injected transport.

## Usage

```ruby
require "pg"

conn = PG.connect("127.0.0.1", 5432, "mastodon", "app", "secret")
r = conn.exec("SELECT id, name FROM accounts ORDER BY id")
r.ntuples          # => 2
r.fields           # => ["id", "name"]
r.ftype(1)         # => 25       (PostgreSQL text type OID)
r.getvalue(0, 1)   # => "alice"    (nil for NULL)
r.cmd_tag          # => "SELECT 2"
r.cmd_status       # => "SELECT 2" (pg-gem alias)
r.cmd_tuples       # => 2

# parameters travel apart from the SQL ($1, $2, ...); nil is NULL
r = conn.exec_params("SELECT name FROM accounts WHERE id = $1", ["1"])
r.getvalue(0, 0)   # => "alice"

conn.prepare("by_id", "SELECT name FROM accounts WHERE id = $1")
conn.exec_prepared("by_id", ["2"]).getvalue(0, 0)   # => "bob"
conn.close_prepared("by_id")

conn.transaction_status   # => PG::PQTRANS_IDLE (or _INTRANS, _INERROR)
conn.server_version       # => 180001 (18.1, numbered as PQserverVersion)
conn.parameter_status("TimeZone")   # => "UTC" (nil if not cached)
```

`parameter_status` reads the latest value reported after authentication.
The cache holds `server_version` and up to 128 other names. You can still
read it after `close`, when the `server_version` method raises
`PG::ConnectionBad`. The client ignores reports before `AuthenticationOk`
([#32](https://github.com/roundhouse-rb/spinel-pg/issues/32)).

A host that starts with `/` is the directory of the server's unix socket,
as in libpq: `PG.connect("/tmp", 5432, ...)` opens `/tmp/.s.PGSQL.5432`.

## Connection strings

`PG.parse_conninfo` reads a `postgres://` or `postgresql://` URI, or a
libpq `key=value` string, as libpq 18's `PQconninfoParse` does. Like
that function it reads no environment and fills in no defaults:

```ruby
info = PG.parse_conninfo("postgresql://app:p%2Bw@[::1]:5433/app?application_name=web")
info["password"]   # => "p+w"   (nil when not given)
info["host"]       # => "::1"
info.keys          # => ["user", "password", "dbname", "host", "port", "application_name"]
info.inspect       # => #<PgConnInfo user="app" password=[redacted] ...>
```

- URIs are percent-decoded once, so `%2B` is `+` and a literal `+` stays
  `+`. `%00` is refused, and so is a raw space inside a part (libpq 17
  and later drop the ones around it). Userinfo ends at the first `@`, so
  encode an `@` in a password as `%40`.
- `[::1]` brackets an IPv6 host. A host such as `?host=/var/run/postgresql`
  names a unix socket directory, and any libpq keyword can be passed as a
  query parameter. `ssl=true` means `sslmode=require`, as in libpq.
- In `key=value` strings, values may be single-quoted, and a backslash
  escapes the next character.
- An unknown keyword raises `PG::ConnectionBad`, as libpq refuses it.
  Messages name a known keyword or the part of the URI, never a value.
  An unknown keyword or a malformed pair is given by its offset, in
  `key=value` strings and URI query parameters alike: a password's
  unquoted space, or raw `&` and `=`, makes its tail read as a keyword. `inspect` and `pretty_print` redact the
  password, `sslpassword`, the SCRAM keys and `oauth_client_secret`.

`PG.connect` takes the pg gem's forms as well as this client's
five-argument one:

```ruby
PG.connect(ENV["DATABASE_URL"])                       # a URI or key=value string
PG.connect("postgresql:///app?host=/var/run/postgresql")
PG.connect("host=db dbname=app", options: "-c TimeZone=UTC")   # keywords override the string
PG.connect(host: "db", port: 5432, dbname: "app", user: "app", application_name: "web")
PG.connect({"host" => "db", "dbname" => "app"})                # a Hash of settings
PG.connect("db", 5432)                                         # the gem's positional order
PG.connect("127.0.0.1", 5432, "app", "app", "secret")          # five: host, port, dbname, user, password
PG.connect(ENV["DATABASE_URL"]) { |conn| conn.exec("SELECT 1") }   # closes conn, returns the block's value
```

Positional arguments follow the gem's order (host, port, options, tty,
dbname, user, password), except that five keep this client's order.
The client ignores tty. A trailing Hash overrides positional arguments
and doesn't count toward the five. Keywords override both. With a Hash
or keywords, five positional arguments resolve like the other forms.

As in the gem, a single string with no `=` or `://` is a host, and `nil`
or `""` names the empty host. With `DATABASE_URL` unset,
`PG.connect(ENV["DATABASE_URL"])` ignores `PGHOST` and uses the default
socket unless `PGHOSTADDR` supplies an address.
A port may be an Integer or a String. As in libpq, blanks, a sign and
leading zeros are allowed.

When the client reads the environment, it fills in missing settings from
the variables listed in [`pg/conninfo.rb`](pg/conninfo.rb)
(`PGHOST`, `PGHOSTADDR`, `PGPORT`, `PGUSER`, `PGPASSWORD`, `PGDATABASE`,
`PGAPPNAME`, `PGOPTIONS` and others), then uses its own defaults.
These are port 5432, the socket directory `/tmp`,
the user from `$USER` (or `postgres` if empty or unset), and a database
named after the user. libpq asks the operating system for the user.
As in libpq, a setting given as an empty string counts as
given: `host=''` takes the default, not `PGHOST`. A `hostaddr`, which
must be a numeric IP address, is where the client connects.

The environment variable for `sslmode` is `PGSSLMODE`. If neither the
arguments nor `PGSSLMODE` set `sslmode`, a value starting with `1` in the
deprecated `PGREQUIRESSL` variable means `sslmode=require`. In a connection
string, `requiressl=1` means `sslmode=require`.

Five positional arguments alone follow spinel-pg's own rule, since libpq
has no such form. The client reads only `PGSSLMODE` and its fallback
`PGREQUIRESSL`. If the mode requires TLS, the client refuses the connection.

`options` and `application_name` travel in the StartupMessage, so
`options: "-c TimeZone=UTC -c search_path=app,public"` costs no round
trip after connecting. `application_name`, else `PGAPPNAME`, counts even
when empty, as in libpq; only when neither is set does
`fallback_application_name` apply. The pg gem also fills
`fallback_application_name` with the program's name; this client does not.

The client refuses the following settings with `PG::ConnectionBad` before
opening a socket. The message names the setting.

- `sslmode` `require`, `verify-ca` and `verify-full`, `sslnegotiation=direct`,
  `sslcertmode=require` and `sslrootcert=system`, because TLS is not
  implemented. `disable`, `allow` and `prefer` connect without TLS, as
  libpq does when the server refuses SSL. Against a server that offers
  SSL, libpq's `prefer`, its default, would encrypt; this client does not.
- An empty `sslmode`, `sslnegotiation`, `sslcertmode`, `gssencmode`,
  `channel_binding`, `target_session_attrs`, `min_protocol_version`,
  `max_protocol_version`, `load_balance_hosts` or `service`, given or in
  the environment, as libpq refuses it. For example, the client refuses
  `sslmode=''` even with `PGSSLMODE=require`.
- Multi-host lists in `host`, `hostaddr` or `port`, and hostnames such as
  `localhost` in `hostaddr`.
- `service` and a nonempty `passfile` (including `PGSERVICE` and
  `PGPASSFILE`). The client doesn't read `~/.pgpass`.
- Nonempty `require_auth` or `requirepeer`, `replication` other than
  empty or false, `target_session_attrs` other than `any`, `gssencmode` or
  `channel_binding` set to `require`, `min_protocol_version` above 3.0,
  `max_protocol_version` other than 3.0, 3.2 or `latest`,
  `load_balance_hosts` other than `disable` or `random`, and
  `client_encoding` other than `UTF8`, `UTF-8`, `UTF_8` or `UNICODE` (in
  any case). An empty `client_encoding` is allowed as a setting but
  refused in `options`.

The client accepts `connect_timeout`, the keepalive settings,
`tcp_user_timeout`, `scram_client_key`, `scram_server_key`, `sslsni` and the
remaining GSS, OAuth and TLS file settings without applying them yet.

`test/support/conninfo_cases.rb` holds 100 inputs, 15 resolution cases
and 30 refused settings with libpq's answers; `test/conninfo_test.rb`
checks them on both runtimes.

`ftype(column)` reports the PostgreSQL type OID from the result's
RowDescription, including zero-row results. Column indexes are zero-based.
Compatibility covers Integer indexes in the signed 32-bit range; within
that range, an index outside `0...nfields` raises `ArgumentError`, as in
the pg gem. The gem's index coercion (for example, Float or `to_int`) and
exception behavior for nil or integers outside that range are not mirrored.
Values still arrive as text or nil: interpreting the OID and converting
values belongs to the caller.

`cmd_status` is an alias spelling for `cmd_tag` (matching `PQcmdStatus`
and the pg gem; `""` for empty queries, `prepare`, and `close_prepared`).
`cmd_tuples` returns the affected-row count as an Integer, matching the
pg gem over libpq 18's `PQcmdTuples`: it parses the count from `INSERT`,
`SELECT` (including `CREATE TABLE AS`), `DELETE`, `UPDATE`, `FETCH`,
`MERGE`, `MOVE`, and `COPY` tags, and returns `0` for DDL, transaction
commands, empty queries, unrecognized tags and malformed counts. Counts above
signed 64-bit `LONG_MAX` clamp to `9223372036854775807`, matching 64-bit
pg's `strtol`.

## Server errors

Server errors raise `PG::ServerError` subclasses with the same names and
server hierarchy as the pg gem's included classes. Shared adapter code can
read SQLSTATE and diagnostics through the gem's access path:

```ruby
begin
  conn.exec_params("INSERT INTO accounts (id) VALUES ($1)", ["1"])
rescue PG::Error => e
  state = e.result.error_field(PG::PG_DIAG_SQLSTATE)           # "23505"
  detail = e.result.error_field(PG::PG_DIAG_MESSAGE_DETAIL)
  constraint = e.result.error_field(PG::PG_DIAG_CONSTRAINT_NAME)
  # Map state to the application's exception; no message matching needed.
end
```

Every ErrorResponse field is retained, including unknown future tokens.
`error_field` takes the integer byte identifier, as in libpq; all 18
`PG::PG_DIAG_*` constants have the pg gem's names and values. Missing fields
return nil, present empty fields return `""`, and values are UTF-8 strings.
`result_error_field` is an alias spelling. The attached `PgErrorResult`
provides diagnostics, rather than the gem's complete `PG::Result` interface.
The exception's message remains `"pg: SEVERITY: message"`; `error` also
returns that message. Detail, hint and positions are accessed as fields.

All SQLSTATE codes Rails 8.1's PostgreSQL adapter translates have specific
classes, along with common query errors:

| SQLSTATE | PG class | SQLSTATE | PG class |
| --- | --- | --- | --- |
| 22001 | StringDataRightTruncation | 22003 | NumericValueOutOfRange |
| 22012 | DivisionByZero | 22P02 | InvalidTextRepresentation |
| 23502 | NotNullViolation | 23503 | ForeignKeyViolation |
| 23505 | UniqueViolation | 23514 | CheckViolation |
| 23P01 | ExclusionViolation | 25P02 | InFailedSqlTransaction |
| 40001 | TRSerializationFailure | 40P01 | TRDeadlockDetected |
| 42601 | SyntaxError | 42703 | UndefinedColumn |
| 42P01 | UndefinedTable | 42P04 | DuplicateDatabase |
| 55P03 | LockNotAvailable | 57014 | QueryCanceled |
| 57P01 | AdminShutdown | | |

Other codes fall back by their first two bytes: `0A` FeatureNotSupported,
`08` ConnectionException, `22` DataException, `23`
IntegrityConstraintViolation, `25` InvalidTransactionState, `26`
InvalidSqlStatementName, `28` InvalidAuthorizationSpecification (with
`28P01` InvalidPassword), `3D` InvalidCatalogName, `40` TransactionRollback,
`42` SyntaxErrorOrAccessRuleViolation, `53` InsufficientResources, `55`
ObjectNotInPrerequisiteState, `57` OperatorIntervention, and `XX`
InternalError. An unrecognized class or missing SQLSTATE uses
`PG::ServerError`. This is a subset of the gem's SQLSTATE class catalog.

`PG::Error` inherits directly from `StandardError`, as in pg. This matters
to Rails: its generic exception translation leaves `RuntimeError` unchanged
instead of wrapping an unmapped SQLSTATE in `ActiveRecord::StatementInvalid`.
Server errors no longer match a legacy `rescue RuntimeError`; change those
handlers to `rescue PG::Error` (or `StandardError` for a general handler).
An earlier `rescue RuntimeError` will not intercept a later `rescue PG::Error`.
Bare rescues still catch server errors. A lost connection raises
`PG::ConnectionBad`, and unsupported client-streaming COPY commands drain
through ReadyForQuery so the connection stays usable, raising
`PG::FeatureNotSupported` (with an empty `PgErrorResult`) unless a real
server error arrives instead (which raises its SQLSTATE class); local
validation failures retain their existing exceptions. If the refusal itself
can't be written, the connection is closed (`ready?` is false) and can't be
reused: a server error that had already arrived still raises its SQLSTATE
class, and `PG::ConnectionBad` is raised otherwise.

This supplies shared SQLSTATE mapping, not a drop-in Rails adapter. Rails'
cached-plan check can use `result_error_field` with SQLSTATE `0A000` and
source function `RevalidateCachedQuery`. Its warning path needs
`set_notice_receiver` and `PG::Result::PG_DIAG_*`. Those APIs are not supplied.
The missing-SQLSTATE fallback here is `PG::ServerError`, while pg's result
lookup uses `PG::UnableToSend`. Startup errors also differ: this client
retains their server diagnostics; pg raises `PG::ConnectionBad` without a
result. Session-ending query errors can also become `PG::ConnectionBad`
without a result in pg, while this client retains the server's SQLSTATE.
Exception constructors and the gem's `connection` accessor are not mirrored,
and messages retain the format described above.

A server error raises after the reply is drained through ReadyForQuery, so
the connection stays usable. `transaction_status` reports the server's
state: on `PG::PQTRANS_INERROR`, recover with `ROLLBACK` or `ROLLBACK TO
SAVEPOINT`. FATAL and PANIC errors raise at once without waiting for
ReadyForQuery; non-localized severity (`V`) decides, with `S` as the fallback.
Once the connection is lost, `ready?` is false and later queries raise
`PG::ConnectionBad` without writing.

Unsupported client-streaming `COPY` commands (`COPY ... FROM STDIN` and
`COPY ... TO STDOUT`) drain through ReadyForQuery and raise
`PG::FeatureNotSupported` (with an empty `PgErrorResult`), unless a real
server error arrives instead (which raises its SQLSTATE class). Because
this client drains `COPY ... TO STDOUT` instead of requesting cancellation
over a separate connection, the statement runs on the server and its output
is discarded: raising the exception does not undo work that already ran,
callers must not retry on the assumption that nothing ran, and normal
transaction rules decide whether it commits (for example
`COPY (INSERT ... RETURNING ...) TO STDOUT`, `INSERT ...; COPY t TO STDOUT`,
`COPY t TO STDOUT; INSERT ...`, or `COPY t TO STDOUT; COMMIT`), while an
open transaction stays `PG::PQTRANS_INTRANS` and can still be rolled back.
`COPY ... FROM STDIN` is aborted by `CopyFail`, so an open transaction goes
to `PG::PQTRANS_INERROR` (for example `BEGIN; COPY t FROM STDIN`).

## Auth: trust, cleartext, SCRAM-SHA-256

SCRAM uses pure-Ruby SHA-256, HMAC and PBKDF2 (`pg/scram.rb`).
Its intermediate keys are raw 32-byte digests that can contain NULs.
Early versions of Spinel's `sp_crypto` truncated them at the first NUL.
Spinel [fixed that](https://github.com/matz/spinel/issues/1779).
The tests on both runtimes use published vectors (FIPS 180-4, RFC 4231
and the full RFC 7677 SCRAM exchange). The live test starts PostgreSQL
with `--auth=scram-sha-256` and checks both a good and a bad password.

The client doesn't implement MD5 auth. PostgreSQL has defaulted to
[SCRAM for new passwords](https://www.postgresql.org/docs/14/release-14.html) since 14.

## Tests

```sh
spin test    # wire, scram + client lanes also run under CRuby and must match
```

The live lanes (`live_test`, `live_scram_test`, `live_extended_test`,
`live_errors_test`, `live_copy_test`, `live_overlap_test`,
`live_cmd_tuples_test`, `live_merge_test`, `live_returning_test`,
`live_conninfo_test`, `live_zero_col_test`)
initdb throwaway instances on private ports and tear them down; they need
`initdb`/`pg_ctl`/`postgres` on PATH (brew:
`/opt/homebrew/opt/postgresql@18/bin`). Snapshots committed.

The command-status and tuple-count cases in `test/support/cmd_tuples_cases.rb`
also run through the pg gem: require that file and call
`run_live_cmd_tuples(connection, copy_path, false)` against a disposable
UTF8/C-locale database for direct comparison with `live_cmd_tuples_test.rb`.
`run_live_merge_cmd_tuples(connection, false)` runs the MERGE cases of
`live_merge_test.rb`, on PostgreSQL 15 and newer.
`run_live_returning_cmd_tuples(connection, false)` runs the
`MERGE ... RETURNING` case of `live_returning_test.rb`, on PostgreSQL 17 and
newer. Each helper leaves at least one table behind, and the first two also
leave named statements prepared, so use a new connection and a fresh schema to
repeat a helper on the same database.

`ruby test/support/conninfo_oracle.rb` checks the expectations in
`test/support/conninfo_cases.rb` and the keyword cases against libpq
itself through the pg gem. The shared cases in
`test/support/conninfo_live_cases.rb` print the same lines through the
pg gem and spinel-pg. `live_conninfo_test` adds spinel-pg-only cases.

The structured-error cases in `test/support/error_cases.rb` also run through
the pg gem: require that file and call `run_live_errors(connection, true)`
against a disposable UTF8/C-locale database. It prints classes and all 18
diagnostic fields for comparison with spinel-pg on the same server. The
serialization, deadlock, lock, cancellation, unknown-code and custom
diagnostic cases inject SQLSTATE with `RAISE`. The other violations use
real failing statements. To build the gem against Homebrew's libpq, run
`gem install pg --platform=ruby -- --with-pg-config=/opt/homebrew/opt/libpq/bin/pg_config`.

## v0.1 exclusion ledger

- **Extended query**: text parameters only, no parameter type OIDs
  (cast in the SQL where the server can't infer one), no statement
  cache.
- **Error compatibility**: a subset of the gem's SQLSTATE classes;
  diagnostic results expose fields, not the full `PG::Result` API. Messages
  keep the client's existing format. Local errors such as an invalid
  column index can raise `ArgumentError`.
- **MD5 auth**, **TLS** (see [connection settings](#connection-strings)),
  **client-streaming COPY** (`COPY ... FROM STDIN` and `COPY ... TO STDOUT`
  are [refused](#server-errors), while server-side file `COPY` works),
  **LISTEN/NOTIFY callbacks**, **named portals and cursor APIs**,
  **binary format results**, **connection pooling**.
- Multi-statement `exec` strings: last result wins.
- Connection settings: no TLS, multi-host lists, service or password
  files; `connect_timeout` and keepalives are accepted but not applied.
- **Encodings other than UTF-8**: startup sets `client_encoding` to
  UTF8, SQL goes out as its bytes, and text comes back tagged UTF-8.
  `SET client_encoding` to anything else isn't supported, and an early
  startup error may hold non-UTF-8 bytes, still tagged UTF-8.

## Spinel notes

- matz/spinel#1778 — `String#include?` used to truncate at NUL bytes.
  Tests still use a byte-exact scan for wire assertions.
- matz/spinel#1779 — `sp_crypto` now uses byte lengths for hash, HMAC
  and PBKDF2 inputs.
- matz/spinel#11269 — on builds before it, a unix-socket read holds its
  worker and the other green threads wait; `unix_overlap` in
  `live_test` checks it (found here).
- On Spinel e5e8f794c, repeated exception `class.name` reads can report a
  stale name after storage is reused; `class.to_s` works. Error tests use
  `class.to_s` for the pg-gem comparison.
- On that compiler, use `rescue PG::Error => e` before calling `e.result`,
  as in the example above. A bare rescue or `rescue StandardError => e`
  dispatches `result` to a built-in exception accessor and can return nil;
  an `is_a?(PG::Error)` guard does not fix that dispatch. Shared adapter code
  must enter diagnostic handling through the typed rescue. Unmodified Rails
  also uses generic rescues and `class.name`, so it needs these workarounds.
- The workaround idioms from spinel-redis carry over (`.to_s` at wire
  boundaries; assign-then-return; sequential statements). #1773/#1775
  themselves were fixed upstream same-day (spinel a7e42e90) — the
  shapes are kept for compatibility with pre-fix builds.
