# Connection settings, dual-runtime. PG.parse_conninfo against what
# libpq 18's PQconninfoParse returns for each case; PG* variables and
# defaults against what libpq resolves (the tables are in
# test/support/conninfo_cases.rb, which test/support/conninfo_oracle.rb
# checks against libpq); then the string-plus-keywords forms, what is
# refused, what is redacted, and the StartupMessage the settings make.
# Passwords are placeholders.
require "pg/conninfo"
require "pg/client"
require_relative "support/conninfo_cases"

def ci_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def ci_render(info)
  out = [""]
  out.delete_at(0)
  info.keys.each { |k| out.push(k + "=[" + info[k].to_s + "]") }
  out.join(" ")
end

def ci_parse(input)
  r = "error"
  begin
    r = ci_render(PG.parse_conninfo(input))
  rescue PG::ConnectionBad
    r = "error"
  end
  r
end

def ci_pairs(params)
  out = [""]
  out.delete_at(0)
  i = 0
  while i + 1 < params.length
    out.push(params[i] + "=" + params[i + 1])
    i += 2
  end
  out.join(",")
end

def ci_resolved(info)
  h = info.setting("host")
  h = info.setting("hostaddr") if h == ""
  h = "/tmp" if h == ""
  "host=[" + h + "] port=[" + info.port.to_s + "] user=[" + info.user + "] dbname=[" + info.dbname +
    "] password=[" + info.password + "] startup=[" + ci_pairs(info.startup_params) + "]"
end

# The message PG::ConnectionBad carries, or "" when nothing is refused.
def ci_refusal(info_source)
  msg = ""
  begin
    PG.parse_conninfo(info_source).check!
  rescue PG::ConnectionBad => e
    msg = e.message
  end
  msg
end

ENV_NAMES = ["PGREQUIRESSL"]
k = 1
while k < PgConnInfo::KEYWORDS.length
  ENV_NAMES.push(PgConnInfo::KEYWORDS[k]) if PgConnInfo::KEYWORDS[k] != "-"
  k += 2
end

def ci_clear_env
  ENV_NAMES.each { |n| ENV.delete(n) }
  ENV["USER"] = "<os user>"
end

# -- parsing: every case in the table ------------------------------------

mismatches = 0
i = 0
while i < CONNINFO_CASES.length
  got = ci_parse(CONNINFO_CASES[i])
  if got != CONNINFO_CASES[i + 1]
    puts "MISMATCH " + CONNINFO_CASES[i] + " => " + got
    mismatches += 1
  end
  i += 2
end
ci_check("parse_cases_" + (CONNINFO_CASES.length / 2).to_s, mismatches == 0)

info = PG.parse_conninfo("postgresql://app@db/app")
ci_check("unset_is_nil", info["password"].nil? && info["host"] == "db")
ci_check("keyword_order", info.keys.join(",") == "user,dbname,host")
changed = PG.parse_conninfo("password=PLACEHOLDER-PW host=h")
changed.keys.each { |k| k.upcase! }
ci_check("keys_are_copies", changed.keys.join(",") == "password,host" && !changed.inspect.include?("PLACEHOLDER") &&
  PG.parse_conninfo("password=x")["password"] == "x")

# -- resolution: explicit, then PG* variables, then libpq's defaults -------

def ci_sslmode(info, want)
  return false unless info.present?("sslmode") == (want != "")
  return false unless info.setting("sslmode") == (want == "refused" ? "" : want)
  begin
    info.check!
    want != "require" && want != "refused"
  rescue PG::ConnectionBad => e
    (want == "require" && e.message.include?("TLS is not implemented")) ||
      (want == "refused" && e.message.include?("sslmode is empty"))
  end
end

i = 0
while i < CONNINFO_SSLMODE.length
  ci_clear_env
  input = CONNINFO_SSLMODE[i]
  conninfo_set_env(CONNINFO_SSLMODE[i + 1])
  want = CONNINFO_SSLMODE[i + 2]
  pair = input.split("=", 2)
  label = input + " / " + CONNINFO_SSLMODE[i + 1]
  ci_check("sslmode string " + label, ci_sslmode(PG.parse_conninfo(input), want))
  ci_check("sslmode keyword " + label, ci_sslmode(PgConnInfo.from_args([], {pair[0] => pair[1]}), want))
  if pair[0] == "host"
    ci_check("sslmode positional " + label, ci_sslmode(PgConnInfo.from_args([pair[1], 5432], {}), want))
  end
  i += 3
end

CONNINFO_SSLMODE_ENVS.each do |vars|
  ci_clear_env
  conninfo_set_env(vars)
  each_mixed_sslmode do |args, settings, want, keyword_mode|
    info = PgConnInfo.from_args(args, settings)
    label = args.inspect + " / " + settings.inspect + " / " + vars
    ci_check("mixed sslmode " + label, ci_sslmode(info, keyword_mode || want))
  end
end

mismatches = 0
i = 0
while i < CONNINFO_RESOLVE.length
  ci_clear_env
  conninfo_set_env(CONNINFO_RESOLVE[i + 1])
  got = ci_resolved(PG.parse_conninfo(CONNINFO_RESOLVE[i]))
  if got != CONNINFO_RESOLVE[i + 2]
    puts "MISMATCH " + CONNINFO_RESOLVE[i] + " / " + CONNINFO_RESOLVE[i + 1] + " => " + got
    mismatches += 1
  end
  i += 3
end
ci_check("resolve_cases_" + (CONNINFO_RESOLVE.length / 3).to_s, mismatches == 0)
ci_clear_env

ci_check("connects_to_hostaddr", PG.parse_conninfo("host=/var/run/postgresql hostaddr=192.0.2.1").host == "192.0.2.1")
ci_check("default_socket_dir", PG.parse_conninfo("").host == "/tmp" && PG.parse_conninfo("").port == 5432)
ci_check("unix_socket_query", PG.parse_conninfo("postgresql:///app?host=/var/run/postgresql").host == "/var/run/postgresql")

# -- PG.connect's arguments (the pg gem's parse_connect_args) --------------

def ci_args(args, settings)
  r = "error"
  begin
    r = ci_render(PgConnInfo.from_args(args, settings))
  rescue PG::ConnectionBad
    r = "error"
  rescue ArgumentError
    r = "ArgumentError"
  end
  r
end

ci_check("args_keywords_override", ci_args(["postgresql://h/d?application_name=a"], {application_name: "b", port: 5440}) ==
  "dbname=[d] host=[h] port=[5440] application_name=[b]")
ci_check("args_keywords_only", ci_args([], {host: "db", port: 5432, dbname: "app", user: "u", password: "p w'\\x"}) ==
  "user=[u] password=[p w'\\x] dbname=[app] host=[db] port=[5432]")
ci_check("args_host_only_dir", ci_args(["/var/run/postgresql"], {}) == "host=[/var/run/postgresql]")
ci_check("args_host_only_name", ci_args(["db.internal"], {dbname: "app"}) == "dbname=[app] host=[db.internal]")
ci_check("args_nil_keyword_is_empty", ci_args(["host=a"], {host: nil}) == "host=[]")
ci_check("args_string_key", ci_args(["host=a"], {"host" => "b"}) == "host=[b]")
ci_check("args_hash", ci_args([{"host" => "a", port: 1}], {}) == "host=[a] port=[1]")
ci_check("args_requiressl", ci_args([], {requiressl: 1}) == "sslmode=[require]")
ci_check("args_none", ci_args([], {}) == "")
ci_check("args_nil_is_empty_host", ci_args([nil], {}) == "host=[]")
ci_check("args_empty_is_empty_host", ci_args([""], {}) == "host=[]")
ci_check("args_two", ci_args(["db", 5432], {}) == "host=[db] port=[5432]")
ci_check("args_two_string_port", ci_args(["db", "5432"], {application_name: "a"}) == "host=[db] port=[5432] application_name=[a]")
ci_check("args_three_gem_order", ci_args(["db", 5432, "-c x=y"], {}) == "host=[db] port=[5432] options=[-c x=y]")
ci_check("args_seven_gem_order", ci_args(["db", 5432, nil, "tty", "app", "u", "pw"], {}) ==
  "user=[u] password=[pw] dbname=[app] host=[db] port=[5432]")
ci_check("args_five_own_order", ci_args(["db", 5432, "app", "u", "pw"], {application_name: "a"}) ==
  "user=[u] password=[pw] dbname=[app] host=[db] port=[5432] application_name=[a]")
ci_check("args_eight", ci_args(["a", 1, nil, nil, "d", "u", "p", "x"], {}) == "ArgumentError")
# A trailing Hash comes off before the positional forms, then keywords.
ci_check("args_string_and_hash", ci_args(["host=a", {dbname: "b"}], {}) == "dbname=[b] host=[a]")
ci_check("args_hash_overrides_positional", ci_args(["db", 5432, {port: 6000, sslmode: "require"}], {}) ==
  "host=[db] port=[6000] sslmode=[require]")
ci_check("args_keywords_override_hash", ci_args(["db", {port: 6000}], {port: 7000}) == "host=[db] port=[7000]")
# A trailing Hash and separate keywords are this client's own form.
ci_check("args_aliases_after_hash", ci_args(["db", {sslmode: "allow"}], {requiressl: "0", sslmode: "require"}) ==
  "host=[db] sslmode=[require]")
ci_check("args_four_and_hash", ci_args(["db", 5432, nil, nil, {dbname: "x"}], {}) == "dbname=[x] host=[db] port=[5432]")
ci_check("args_five_and_hash", ci_args(["db", 5432, "app", "u", "pw", {sslmode: "disable"}], {}) ==
  "user=[u] password=[pw] dbname=[app] host=[db] port=[5432] sslmode=[disable]")
ci_check("args_seven_and_hash", ci_args(["a", 1, nil, nil, "d", "u", "p", {dbname: "x"}], {}) ==
  "user=[u] password=[p] dbname=[x] host=[a] port=[1]")
ci_check("args_nil_and_hash", ci_args([nil, {"host" => "h"}], {}) == "host=[h]")
bad = ""
begin
  PgConnInfo.from_args([], {bogus: 1})
rescue PG::ConnectionBad => e
  bad = e.message
end
ci_check("args_unknown_keyword", bad == "pg: invalid connection option \"bogus\"")

# -- refused before any socket opens ----------------------------------------

refused = [
  "sslmode=require", "this sslmode value is not supported yet", "sslmode=verify-ca", "this sslmode value",
  "sslmode=verify-full", "this sslmode value", "sslmode=bogus", "this sslmode value",
  "postgresql://h/d?ssl=true", "this sslmode value", "requiressl=1", "this sslmode value",
  "sslnegotiation=direct", "this sslnegotiation value", "sslcertmode=require", "this sslcertmode value",
  "sslrootcert=system", "sslrootcert=system", "gssencmode=require", "this gssencmode value",
  "channel_binding=require", "this channel_binding value", "target_session_attrs=read-write", "this target_session_attrs value",
  "min_protocol_version=3.2", "this min_protocol_version value", "max_protocol_version=2.0", "this max_protocol_version value",
  "load_balance_hosts=RANDOM", "this load_balance_hosts value", "replication=database", "this replication value",
  "client_encoding=LATIN1", "this client_encoding value", "client_encoding=auto", "this client_encoding value",
  "options='-c client_encoding=LATIN1'", "client_encoding in options", "options=--CLIENT-ENCODING=LATIN1", "client_encoding in options",
  "options=-cclient_encoding=LATIN1", "client_encoding in options", "options='-ec client_encoding=latin1'", "client_encoding in options",
  "options='-c TimeZone=UTC -c client_encoding=auto'", "client_encoding in options", "options='-c client_encoding'", "client_encoding in options",
  "service=mysvc", "service is not supported", "passfile=/etc/pgpass", "passfile is not supported",
  "require_auth=scram-sha-256", "require_auth is not supported", "requirepeer=postgres", "requirepeer is not supported",
  "host=a,b", "multi-host lists are not supported yet (host)", "port=5432,5433", "multi-host lists are not supported yet (port)",
  "hostaddr=10.0.0.1,10.0.0.2", "(hostaddr)", "postgresql://h1,h2/d", "(host)",
  "hostaddr=/tmp", "hostaddr is not a numeric IP address", "hostaddr=localhost", "hostaddr is not a numeric IP address",
  "hostaddr=db1", "hostaddr is not a numeric IP address",
  "port=abc", "invalid port number", "port=0", "invalid port number", "port=70000", "invalid port number",
  "port=-1", "invalid port number", "port=' '", "invalid port number", "port='1 2'", "invalid port number",
  "port=0x10", "invalid port number", "port=99999999999", "invalid port number",
]
i = 0
while i < refused.length
  ci_check("refuse " + refused[i], ci_refusal(refused[i]).include?(refused[i + 1]))
  i += 2
end
ci_check("refuse_tls_note", ci_refusal("sslmode=require").include?("TLS is not implemented"))

# What libpq refuses (the table is checked against libpq), this client refuses.
mismatches = 0
i = 0
while i < CONNINFO_REFUSED.length
  ci_clear_env
  conninfo_set_env(CONNINFO_REFUSED[i + 1])
  if ci_refusal(CONNINFO_REFUSED[i]) == ""
    puts "ACCEPTED " + CONNINFO_REFUSED[i] + " / " + CONNINFO_REFUSED[i + 1]
    mismatches += 1
  end
  i += 2
end
ci_clear_env
ci_check("refused_cases_" + (CONNINFO_REFUSED.length / 2).to_s, mismatches == 0)

# Given as "", these never fall back to libpq's default; libpq refuses them.
PgConnInfo::NOT_EMPTY.each do |key|
  ci_check("refuse_empty " + key, ci_refusal("host=db " + key + "=''").include?(key + " is empty"))
  ci_clear_env
  ENV[PgConnInfo::KEYWORDS[PgConnInfo::KEYWORDS.index(key).to_i + 1]] = ""
  ci_check("refuse_env_empty " + key, ci_refusal("host=db").include?(key + " is empty"))
  ci_clear_env
end
ENV["PGSSLMODE"] = "require"
ci_check("empty_never_weakens_env_sslmode", ci_refusal("host=db sslmode=''").include?("sslmode is empty"))
nil_kw = ""
begin
  PgConnInfo.from_args([], {host: "db", sslmode: nil}).check!
rescue PG::ConnectionBad => e
  nil_kw = e.message
end
ci_check("nil_never_weakens_env_sslmode", nil_kw.include?("sslmode is empty"))
ENV["PGSSLMODE"] = "verify-full"
ci_check("refuse_env_sslmode", ci_refusal("host=db").include?("this sslmode value"))
ci_check("explicit_beats_env_sslmode", ci_refusal("host=db sslmode=disable") == "")
ci_clear_env
ENV["PGSERVICE"] = "mysvc"
ci_check("refuse_env_service", ci_refusal("").include?("service is not supported"))
ci_clear_env
ENV["PGPASSFILE"] = "/etc/pgpass"
ci_check("refuse_env_passfile", ci_refusal("").include?("passfile is not supported"))
ci_clear_env

accepted = ["", "sslmode=disable", "sslmode=allow", "sslmode=prefer", "gssencmode=disable",
  "channel_binding=disable", "client_encoding=UTF8", "client_encoding=UNICODE", "client_encoding=Utf8",
  "client_encoding=UTF_8", "client_encoding=''", "target_session_attrs=any", "replication=false",
  "replication=FALSE", "replication=f", "replication=N", "replication=''", "max_protocol_version=3.2",
  "max_protocol_version=latest", "load_balance_hosts=random", "passfile=''", "require_auth=''",
  "sslrootcert=/etc/ssl/root.crt", "connect_timeout=5 keepalives=1", "postgresql://[::1]:5433/d",
  "hostaddr=127.0.0.1", "hostaddr=::1", "hostaddr=::ffff:192.0.2.1", "hostaddr='fe80::1%lo0'", "hostaddr=127.1", "hostaddr=''",
  "options='-c application_name=client_encoding_probe'", "options='-c client_encoding=UTF8'",
  "options='-c TimeZone=UTC --client-encoding=Unicode'", "options='-c application_name=a\\\\ -c\\\\ client_encoding=LATIN1'"]
accepted.each { |s| ci_check("accept " + s, ci_refusal(s) == "") }

ports = ["0016471", " 16471", "16471 ", "+16471", "\t+0016471\n"]
ports.each { |p| ci_check("port " + p.strip, PG.parse_conninfo("port='" + p + "'").port == 16471) }

# application_name given as "" (or PGAPPNAME="") is sent as nothing, as in libpq.
ci_check("app_explicit_empty", PG.parse_conninfo("application_name='' fallback_application_name=fb").startup_params.length == 0)
ENV["PGAPPNAME"] = ""
ci_check("app_env_empty", PG.parse_conninfo("fallback_application_name=fb").startup_params.length == 0)
ENV["PGAPPNAME"] = "envapp"
ci_check("app_empty_over_env", PG.parse_conninfo("application_name='' fallback_application_name=fb").startup_params.length == 0)
ci_clear_env

# -- secrets stay out of inspect and error messages ------------------------

secret = PG.parse_conninfo("postgresql://u:PLACEHOLDER-PW@h/d?sslpassword=PLACEHOLDER-KEY")
shown = secret.inspect
ci_check("inspect_redacts", !shown.include?("PLACEHOLDER") && shown.include?("password=[redacted]") &&
  shown.include?("sslpassword=[redacted]") && shown.include?("host=\"h\""))
ci_check("to_s_redacts", !secret.to_s.include?("PLACEHOLDER"))

class CiPrinter
  def initialize
    @s = ""
  end

  def text(s)
    @s = @s + s
  end

  def s
    @s
  end
end
q = CiPrinter.new
secret.pretty_print(q)
ci_check("pretty_print_redacts", q.s == shown)

# Every parser error, each reached with a marker password (MARKA, MARKB
# its parts), and the fixed text that shows which path raised. No part
# of the marker may appear in the message.
leaks = [
  "password=MARKA MARKB", "missing \"=\" after offset",
  "password=MARKA MARKB=1", "invalid connection option at offset",
  "password='MARKA", "unterminated quoted string",
  "password=MARKA\0MARKB", "a NUL byte in password",
  "postgresql://u:MARKA@[::1", "no \"]\" after the IPv6 host",
  "postgresql://u:MARKA@[]/d", "empty IPv6 host",
  "postgresql://u:MARKA@[::1]x/d", "unexpected character after the IPv6 host",
  "postgresql://u:MARKA@[::1]\0/d?sslmode=verify-full", "unexpected character after the IPv6 host",
  "postgresql://MARKA%zz@h", "bad percent-encoding in the user",
  "postgresql://u:MARKA%zz@h", "bad percent-encoding in the password",
  "postgresql://u:MARKA%00@h", "%00 in the password",
  "postgresql://u:MARKA MARKB@h", "a space in the password",
  "postgresql://MARKA%zz/d", "bad percent-encoding in the host",
  "postgresql://h:MARKA%zz/d", "bad percent-encoding in the port",
  "postgresql://h/MARKA%zz", "bad percent-encoding in the dbname",
  "postgresql://h/d?MARKA%zz=1", "bad percent-encoding in the query parameter name",
  "postgresql://h/d?MARKA MARKB=1", "a space in the query parameter name",
  "postgresql://h/d?password=MARKA%zz", "bad percent-encoding in the password",
  "postgresql://h/d?password=MARKA%00", "%00 in the password",
  "postgresql://h/d?password=MARKA MARKB", "a space in the password",
  "postgresql://h/d?password=MARKA=MARKB", "extra \"=\" in the query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB", "missing \"=\" in the query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=1", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=1%zz", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=a b", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=a%00b", "invalid URI query parameter at offset",
  "postgresql://u:MARKA?MARKB=1", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&ssl=MARKB", "invalid URI query parameter at offset",
  "requiressl=1\0MARKA", "a NUL byte in requiressl",
  "postgresql://h/d?requiressl=1\0MARKA", "a NUL byte in requiressl",
  "password=MARKA port=abc", "invalid port number",
  "password=MARKA host=a,b", "multi-host lists are not supported yet",
  "postgresql://u:MARKA@h/d?sslmode=require", "this sslmode value is not supported yet",
  "postgresql://u:MARKA/1@h/d", "invalid port number",
  "postgresql://u:MARKA@h:MARKB/d", "invalid port number",
  "postgresql://h/d?password=MARKA&sslmode=MARKB", "this sslmode value is not supported yet",
  "postgresql://h/d?password=MARKA&replication=MARKB", "this replication value is not supported yet",
  "postgresql://h/d?password=MARKA&hostaddr=MARKB", "hostaddr is not a numeric IP address",
  "postgresql://h/d?password=MARKA&options=-c%20client_encoding%3DMARKB", "client_encoding in options",
  "postgresql://h/d?password=MARKA&service=MARKB", "service is not supported yet",
]
i = 0
while i < leaks.length
  msg = ""
  begin
    PG.parse_conninfo(leaks[i]).check!
  rescue PG::ConnectionBad => e
    msg = e.message
  end
  ci_check("no_leak_" + (i / 2).to_s, msg.start_with?("pg: ") && msg.include?(leaks[i + 1]) && !msg.include?("MARK"))
  i += 2
end
ci_check("raw_nul_rejected", ci_parse("host=a\0b") == "error" && ci_parse("host=ab") == "host=[ab]")

# requiressl is checked as given, before it becomes sslmode=require.
ci_check("nul_after_alias_rejected", ci_parse("requiressl=1\0tail") == "error" &&
  ci_parse("requiressl=1") == "sslmode=[require]" && ci_parse("requiressl=0") == "sslmode=[prefer]")

# -- a long value parses in linear time ------------------------------------

# A key=value string and a URI with values of about n bytes: plain,
# escaped, percent-encoded, and a list of n / 2 hosts. String#+ per
# byte made 64 KiB cost about 2 GiB of copying.
def ci_long(n)
  ["options=" + ("a" * n) + " application_name='" + ("b\\'" * (n / 3)) + "'",
    "postgresql://" + ("h," * (n / 2)) + "h/d?options=" + ("c%41" * (n / 4))]
end

# CPU seconds for the best of 5 parses of both, so other processes and
# a collection in one run don't count.
def ci_seconds(inputs)
  best = 1000.0
  k = 0
  while k < 5
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    PG.parse_conninfo(inputs[0])
    PG.parse_conninfo(inputs[1])
    t = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    best = t if t < best
    k += 1
  end
  best
end

long = ci_long(65536)
kv = PG.parse_conninfo(long[0])
uri = PG.parse_conninfo(long[1])
ci_check("long_values_parse", kv["options"] == "a" * 65536 && kv["application_name"] == "b'" * 21845 &&
  uri["host"].bytesize == 65537 && uri["options"] == "cA" * 16384)
# 16 times the bytes: about 16 times as long when linear, 256 when quadratic.
short_s = ci_seconds(ci_long(4096))
long_s = ci_seconds(long)
ci_check("long_values_linear", long_s < short_s * 32 + 0.005)

# -- the settings ride in the StartupMessage --------------------------------

def ci_startup_bytes(pairs)
  z = "\0".b
  body = PgWire.be32(196608) + "user".b + z + "u".b + z + "database".b + z + "d".b + z
  i = 0
  while i + 1 < pairs.length
    body = body + pairs[i].b + z + pairs[i + 1].b + z
    i += 2
  end
  body = body + "client_encoding".b + z + "UTF8".b + z + z
  PgWire.be32(body.bytesize + 4) + body
end

none = PG.parse_conninfo("").startup_params
ci_check("startup_unchanged_without_params", PgWire.startup("u", "d") == ci_startup_bytes(none) && PgWire.startup("u", "d", none) == PgWire.startup("u", "d"))
info = PG.parse_conninfo("postgresql://u@h/d?application_name=web&options=-c%20TimeZone%3DUTC%20-c%20search_path%3Dapp")
params = info.startup_params
ci_check("startup_params", ci_pairs(params) == "options=-c TimeZone=UTC -c search_path=app,application_name=web")
ci_check("startup_bytes", PgWire.startup(info.user, info.dbname, params) == ci_startup_bytes(params))

class CiTransport
  def initialize(reply)
    @reply = reply
    @sent = false
    @written = "".b
  end

  def write(data)
    @written = @written + data.b
    data.bytesize
  end

  def read_some(max)
    return "".b if @sent
    @sent = true
    @reply
  end

  def close
    0
  end

  def written
    @written
  end
end

trust = "R".b + PgWire.be32(8) + PgWire.be32(0) + "Z".b + PgWire.be32(5) + "I".b
t = CiTransport.new(trust)
c = PgClientCore.new(t, info.user, info.dbname, info.password, "nonce", "h", 5432, params)
c.connect!
ci_check("one_round_trip", c.ready? && t.written == PgWire.startup("u", "d", params))
