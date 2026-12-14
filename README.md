# pg (spinel-pg)

**A PostgreSQL client in plain Ruby that [Spinel](https://github.com/matz/spinel) compiles to native code. It links no libpq.**

Spinel compiles Ruby ahead of time and can't load CRuby's C extensions, so its programs can't use the `pg` gem. A stack can bind libpq through FFI instead, as Snails and Tep do. spinel-pg speaks PostgreSQL's wire protocol in Ruby, so the binary needs no C client library at all. The goal is one production-grade driver that every Ruby stack on Spinel can share.

**What works today, on main:**
- It connects over TCP or a unix socket. Unix sockets, `cmd_tuples`, `cmd_status` and `PG.parse_conninfo` are on main, but not in the v0.2.0 tag.
- There is no TLS yet, so a service that requires it can be reached only through a local TLS proxy.
- `PG.connect` takes positional arguments, and results come back as text.
- The unit tests also run on CRuby, and both runtimes must print the same.

## Install

Run `spin add pg --git https://github.com/roundhouse-rb/spinel-pg` to use main. It records the commit it resolves in `spin.lock`, so later builds stay on that commit. To move to a newer main, run `spin remove pg`, then the same `spin add`. To pin the last tag instead, put this in `spin.toml`:

```toml
[dependencies]
pg = { git = "https://github.com/roundhouse-rb/spinel-pg", ref = "v0.2.0" }
```

The tag lacks unix sockets, `cmd_tuples` and `cmd_status`. Then:

```ruby
require "pg"

conn = PG.connect("127.0.0.1", 5432, "app", "app", "secret")
conn.exec("SELECT 1").getvalue(0, 0)   # => "1"
```

[Usage](#usage) has the full API.

## Progress

**Toward production: 15 shipped, 1 in review, 5 next, 9 planned, 2 not planned.**

Updated 2026-11-29, with main at `edefa2e`. Every PR that changes a row also updates it here.

- **Shipped** means merged to main. The last tag is v0.2.0 (Oct 17), and Roundhouse pins it, so the work merged since then hasn't reached Roundhouse's users yet. That work is [#11](https://github.com/roundhouse-rb/spinel-pg/pull/11)–[#15](https://github.com/roundhouse-rb/spinel-pg/pull/15), [#21](https://github.com/roundhouse-rb/spinel-pg/pull/21), [#22](https://github.com/roundhouse-rb/spinel-pg/pull/22), [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) and [#27](https://github.com/roundhouse-rb/spinel-pg/pull/27).
- **Tested on** Spinel `862f66d19` with PostgreSQL 18.3: 18 of 18 tests pass. PostgreSQL 17.12 passed 15 of 15 before [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) and [#27](https://github.com/roundhouse-rb/spinel-pg/pull/27) added tests.
- **On CRuby 4.0.7,** the 11 unit tests also pass, with and without frozen string literals (22 of 22). `script/matrix` prints these counts.

### Connecting

| Capability | Status | Where |
| --- | --- | --- |
| TCP connections | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Unix sockets, when the host is a directory | Shipped | [#13](https://github.com/roundhouse-rb/spinel-pg/pull/13) |
| Trust, cleartext and SCRAM-SHA-256 auth | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Connection strings: `postgres://` URIs and `key=value`, read as libpq 18 reads them | Shipped | [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) |
| `PG.connect` with a URI, conninfo string, Hash or keywords | Next | [#16](https://github.com/roundhouse-rb/spinel-pg/issues/16) |
| Refuse `AuthenticationOk` inside a SCRAM exchange | In review | |
| Stricter SCRAM: refuse what libpq refuses | Next | |
| TLS: `sslmode` up to `verify-full`, `sslrootcert`, SNI, hostname checks | Next | |
| TLS extras: channel binding, client certificates, direct negotiation | Planned | |
| Connect timeout and TCP keepalives | Planned | |
| MD5 passwords | Not planned | PostgreSQL 18 deprecates them |

### Querying

| Capability | Status | Where |
| --- | --- | --- |
| Simple query, text results | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Extended query: `exec_params`, `prepare`, `exec_prepared`, `close_prepared` | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| Result column type OIDs (`ftype`) | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| Query batches keep the final command's result | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| `cmd_tuples` and `cmd_status`, as the pg gem has them | Shipped | [#22](https://github.com/roundhouse-rb/spinel-pg/pull/22) |
| `server_version` and `parameter_status` | In review | [#30](https://github.com/roundhouse-rb/spinel-pg/pull/30) |
| Client-streaming `COPY` refused clearly, and the connection stays usable | In review | [#23](https://github.com/roundhouse-rb/spinel-pg/pull/23) |
| Client-streaming `COPY` (`FROM STDIN`, `TO STDOUT`) | Planned | |
| Query cancel | Planned | |
| `LISTEN` and `NOTIFY` | Planned | |
| Binary results and typed parameters | Planned | |
| Single-pass row decoding: faster multi-row reads, fewer allocations | Shipped | [#27](https://github.com/roundhouse-rb/spinel-pg/pull/27) |
| Pipelined prepare and execute | Planned | [#19](https://github.com/roundhouse-rb/spinel-pg/issues/19) |

### Errors and safety

| Capability | Status | Where |
| --- | --- | --- |
| SQLSTATE error classes in the pg gem's hierarchy, with all 18 diagnostic fields | Shipped | [v0.2.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.2.0) |
| A lost connection raises `PG::ConnectionBad` and refuses later calls | Shipped | [#11](https://github.com/roundhouse-rb/spinel-pg/pull/11), [#15](https://github.com/roundhouse-rb/spinel-pg/pull/15) |
| Passwords, nonces and keys kept out of `inspect`, `pp` and `Marshal` | Shipped | [#21](https://github.com/roundhouse-rb/spinel-pg/pull/21) |
| `getvalue` with a bad index raises `ArgumentError` | Shipped | [#14](https://github.com/roundhouse-rb/spinel-pg/pull/14) |

### Runtimes

| Capability | Status | Where |
| --- | --- | --- |
| Unit tests run on CRuby too, and must print the same | Shipped | [v0.1.0](https://github.com/roundhouse-rb/spinel-pg/tree/v0.1.0) |
| Cooperative transports for fiber schedulers | Next | [#18](https://github.com/roundhouse-rb/spinel-pg/issues/18) |
| Sockets and TLS from Spinel's own `socket` and `openssl` libraries | Next | |
| RBS signatures; `PG::Connection` and `PG::Result` names | Planned | [#20](https://github.com/roundhouse-rb/spinel-pg/issues/20) |
| PostgreSQL 19 in the test matrix | Planned | |
| Encodings other than UTF-8 | Not planned | UTF-8 only; open an issue if you need another |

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

| Workload | spinel-pg main | Row decoding, #27 | October build on libpq |
| --- | ---: | ---: | ---: |
| `list_anonymous` | 2,626 | 2,776 | 5,272 |
| `list_signed_in` | 2,403 | 2,524 | 4,936 |
| `list_by_tag` | 2,639 | 2,753 | 7,160 |
| `feed` | 2,050 | 2,127 | 3,189 |
| `article` | 4,370 | 4,535 | 7,308 |
| `comments` | 6,353 | 6,815 | 13,121 |
| `tags` | 7,003 | 6,972 | 6,411 |

- **The driver's share:** single-pass row decoding ([#27](https://github.com/roundhouse-rb/spinel-pg/pull/27), merged) lifts the app's reads by 4–7%, and lowers its peak memory.
- **The app's share:** on six of the seven reads, the October build on libpq serves 1.6–2.7× the requests, even while sending as many SQL statements or more; on `tags` it serves 0.92×. A second quiet-host run held everything else fixed and gave today's emitted app Spinel's C `JSON.generate` for its JSON rendering. That closed 37–60% of the gap on the four list reads. What remains tracks the statements per request, and the app's runtime prepares each statement on its first use. No run has put libpq under today's app build yet, so the driver's share of the remainder isn't measured.
- **The driver alone:** in a single program running the same queries, #27's decoding is 7–12% faster than a libpq shim on a 20-row list and 20–23% faster on a 500-row scan.
- **Conditions:** PostgreSQL 17, each app limited to 2 CPUs and 1 GiB, 16 virtual users, and host load under 7. Writes vary too much between rounds to compare.

## Principles

1. **Plain Ruby, in CRuby's spelling.** Spinel compiles it and CRuby runs it, and the repo holds no C of its own. Sockets come from Spinel's runtime today; moving to its `socket` and `openssl` libraries is next.
2. **libpq is the reference.** When a behavior is in doubt, do what libpq 18 does, and prove it with a test that runs both.
3. **Fail closed.** A setting the client can't honor raises an error. It never quietly weakens the connection, as an ignored `sslmode` would.
4. **Fix it where it belongs.** A gap in Spinel gets fixed in Spinel first. Workarounds here are temporary, and [Spinel notes](#spinel-notes) lists them.
5. **Every claim has a live test.** The tests start throwaway PostgreSQL servers on private ports.
6. **PostgreSQL 18 first.** 17 is supported. PostgreSQL 19, released Nov 19, 2026, isn't in the test matrix yet.

## What we've learned

- **Matching libpq means matching its edge cases.** The connection-string parser in [#24](https://github.com/roundhouse-rb/spinel-pg/pull/24) agrees with libpq 18.1 on 100 table cases and on 120,000 fuzzed strings. Review found two inputs the parser accepted and libpq refuses, both NUL bytes: one after a bracketed IPv6 host, and one inside a `requiressl` value.
- **Building the driver improves Spinel.** It surfaced two Spinel issues and one fix, all closed upstream:
  - `String#include?` stopped at NUL bytes ([matz/spinel#1778](https://github.com/matz/spinel/issues/1778));
  - `sp_crypto` couldn't take binary keys ([#1779](https://github.com/matz/spinel/issues/1779));
  - a threaded program's unix socket was left non-blocking ([#11269](https://github.com/matz/spinel/pull/11269)).

  Two workarounds in [Spinel notes](#spinel-notes) still have no upstream issue.
- **Real apps find real gaps.** Moving Snails and Tep onto spinel-pg filed [#16](https://github.com/roundhouse-rb/spinel-pg/issues/16)–[#20](https://github.com/roundhouse-rb/spinel-pg/issues/20):
  - connection strings;
  - `cmd_tuples`, since added in [#22](https://github.com/roundhouse-rb/spinel-pg/pull/22);
  - cooperative transports;
  - hot-path speed;
  - RBS signatures.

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
conn.parameter_status("TimeZone")   # => "UTC" (nil if the server never reported it)
```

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
dbname, user, password; tty is ignored), except that five keep this
client's order. Five alone read no environment, as before; with
keywords they resolve like the other forms. As in the gem, a single
string with no `=` or `://` is a host, and `nil` or `""` names the empty
host, so `PG.connect(ENV["DATABASE_URL"])` with the variable unset uses
the default socket, not `PGHOST`. A port may be an Integer or a String,
read as libpq reads it: blanks, a sign and leading zeros are allowed.

What the arguments leave out comes from libpq's environment variables
(`PGHOST`, `PGHOSTADDR`, `PGPORT`, `PGUSER`, `PGPASSWORD`, `PGDATABASE`,
`PGAPPNAME`, `PGOPTIONS` and the rest of libpq's list), then from
libpq's defaults: port 5432, the socket directory `/tmp`, the user from
`$USER` (libpq asks the operating system), and a database named after
the user. As in libpq, a setting given as an empty string counts as
given: `host=''` takes the default, not `PGHOST`. A `hostaddr`, which
must be a numeric IP address, is where the client connects.

`options` and `application_name` travel in the StartupMessage, so
`options: "-c TimeZone=UTC -c search_path=app,public"` costs no round
trip after connecting. `application_name`, else `PGAPPNAME`, counts even
when empty, as in libpq; only when neither is set does
`fallback_application_name` apply. The pg gem also fills
`fallback_application_name` with the program's name; this client does not.

These are refused with `PG::ConnectionBad` before any socket opens. The
message names the setting, never its value:

- `sslmode` `require`, `verify-ca` and `verify-full`, `sslnegotiation=direct`,
  `sslcertmode=require` and `sslrootcert=system`, because TLS is not
  implemented. `disable`, `allow` and `prefer` connect without TLS, as
  libpq does when the server refuses SSL. Against a server that offers
  SSL, libpq's `prefer`, its default, would encrypt; this client does not.
- An empty `sslmode`, `sslnegotiation`, `sslcertmode`, `gssencmode`,
  `channel_binding`, `target_session_attrs`, `min_protocol_version`,
  `max_protocol_version`, `load_balance_hosts` or `service`, given or in
  the environment, as libpq refuses it. An empty setting never falls back
  to a weaker default: `sslmode=''` with `PGSSLMODE=require` is refused.
- Multi-host lists in `host`, `hostaddr` or `port`, and a `hostaddr` that
  is not a numeric IP address.
- `service` and `passfile` (and `PGSERVICE`, `PGPASSFILE`); `~/.pgpass` is
  not read.
- `require_auth`, `requirepeer`, `replication` other than false,
  `target_session_attrs` other than `any`, `gssencmode` or
  `channel_binding` set to `require`, `min_protocol_version` above 3.0,
  `max_protocol_version` other than 3.0, 3.2 or `latest`,
  `load_balance_hosts` other than `disable` or `random`, and
  `client_encoding` other than UTF8 (in any case, or `UNICODE`), in its
  own setting or through `options`.

Other libpq keywords are accepted and have no effect yet:
`connect_timeout`, the keepalive settings, `tcp_user_timeout`, the GSS
and OAuth settings, and the TLS file settings, which libpq also leaves
unused without TLS.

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
commands, empty queries, and any other or malformed tag. Counts above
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
Once the connection is lost, `ready?` is false and later calls raise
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

SCRAM rides pure-Ruby SHA-256 / HMAC / PBKDF2 (`pg/scram.rb`) rather
than `sp_crypto`: every sp_crypto entry point is `const char *` with
strlen semantics, and SCRAM's intermediate keys are raw 32-byte digests
that routinely contain NULs — they'd silently truncate
(matz/spinel#1779 asks for explicit-length variants). Compiled by
spinel the pure version is native-code speed, and auth runs once per
connection, so PBKDF2's 4096 iterations don't matter. The crypto is
pinned to published vectors (FIPS 180-4, RFC 4231, the full RFC 7677
SCRAM exchange) in the dual-runtime parity lane, and the live lane
authenticates against a real PostgreSQL 17 with `--auth=scram-sha-256`
— including rejecting a wrong password.

MD5 auth is deliberately not implemented (ledgered; servers have
defaulted to SCRAM since PG 14).

## Tests

```sh
spin test    # wire, scram + client lanes also run under CRuby and must match
```

The live lanes (`live_test`, `live_scram_test`, `live_extended_test`,
`live_errors_test`, `live_copy_test`, `live_overlap_test`,
`live_cmd_tuples_test`, `live_merge_test`, `live_returning_test`,
`live_conninfo_test`)
initdb throwaway instances on private ports and tear them down; they need
`initdb`/`pg_ctl`/`postgres` on PATH (brew:
`/opt/homebrew/opt/postgresql@17/bin`). Snapshots committed.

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
itself through the pg gem. `test/support/conninfo_live_cases.rb` prints
the same lines through the pg gem as `live_conninfo_test` prints here.

The structured-error cases in `test/support/error_cases.rb` also run through
the pg gem: require that file and call `run_live_errors(connection, true)`
against a disposable UTF8/C-locale database. It prints classes and all 18
diagnostic fields for comparison with spinel-pg on the same server. The
serialization, deadlock, lock and cancellation cases inject SQLSTATE with
`RAISE`; the other violations use real failing statements. To install the
oracle: `gem install pg -- --with-pg-config=/opt/homebrew/opt/libpq/bin/pg_config`.

## v0.1 exclusion ledger

- **Extended query**: text parameters only, no parameter type OIDs
  (cast in the SQL where the server can't infer one), no statement
  cache.
- **Error compatibility**: a subset of the gem's SQLSTATE classes;
  diagnostic results expose fields, not the full `PG::Result` API. Messages
  keep the client's existing format, and local errors remain untyped.
- **MD5 auth**, **TLS/sslmode** (sp_net TLS = matz/spinel#1054),
  **client-streaming COPY** (`COPY ... FROM STDIN` and `COPY ... TO STDOUT`
  are refused without breaking the session, raising
  `PG::FeatureNotSupported` unless a real server error arrives instead;
  server-side file `COPY` is not refused), **LISTEN/NOTIFY**,
  **portals/cursors**, **binary format results**, **connection
  pooling**.
- Multi-statement `exec` strings: last result wins.
- Connection settings: no TLS, multi-host lists, service or password
  files; `connect_timeout` and keepalives are accepted but not applied.
- **Encodings other than UTF-8**: startup sets `client_encoding` to
  UTF8, SQL goes out as its bytes, and text comes back tagged UTF-8.
  `SET client_encoding` to anything else isn't supported, and an early
  startup error may hold non-UTF-8 bytes, still tagged UTF-8.

## Spinel notes

- matz/spinel#1778 — `String#include?` truncates at NUL bytes; tests
  use a byte-exact scan for wire assertions.
- matz/spinel#1779 — sp_crypto explicit-length variants (found here).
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
