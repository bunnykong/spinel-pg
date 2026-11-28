# Checks test/support/conninfo_cases.rb and the keyword cases of
# test/conninfo_test.rb against libpq itself, through the pg gem, on
# CRuby. It loads the gem, not this package:
#
#   ruby test/support/conninfo_oracle.rb
#
# Nothing connects: each resolution case starts a connection to a
# non-routable hostaddr (or a missing socket) and reads what libpq
# resolved before it gives up. No password file is read.
require "pg"
require "etc"
require_relative "conninfo_cases"

$failed = 0
$checked = 0

def oracle_check(what, input, want, got)
  $checked += 1
  return if want == got
  $failed += 1
  puts "MISMATCH " + what + " " + input.inspect + "\n  table:  " + want + "\n  libpq:  " + got
end

def libpq_parse(input)
  pairs = PG::Connection.conninfo_parse(input).select { |h| h[:val] && h[:keyword] != "fallback_application_name" }
  pairs.map { |h| h[:keyword] + "=[" + h[:val] + "]" }.join(" ").force_encoding("UTF-8")
rescue PG::Error
  "error"
end

i = 0
while i < CONNINFO_CASES.length
  oracle_check("parse", CONNINFO_CASES[i], CONNINFO_CASES[i + 1], libpq_parse(CONNINFO_CASES[i]))
  i += 2
end

env_names = PG::Connection.conndefaults.map { |h| h[:envvar] }.compact
os_user = Etc.getpwuid.name
i = 0
while i < CONNINFO_RESOLVE.length
  input = CONNINFO_RESOLVE[i]
  want = CONNINFO_RESOLVE[i + 2]
  saved = ENV.to_h
  env_names.each { |n| ENV.delete(n) }
  ENV["PGPASSFILE"] = "/nonexistent/conninfo-oracle-pgpass"
  CONNINFO_RESOLVE[i + 1].split(";").each do |pair|
    eq = pair.index("=")
    ENV[pair[0, eq]] = pair[eq + 1..]
  end
  # The gem names the program as fallback_application_name unless one is given.
  conninfo = input
  if !input.include?("fallback_application_name")
    conninfo = input.start_with?("postgresql://") ? input + "&fallback_application_name=" : input + " fallback_application_name=''"
  end
  begin
    c = PG::Connection.connect_start(conninfo)
    h = c.conninfo_hash
    app = h[:application_name].to_s
    app = h[:fallback_application_name].to_s if app == ""
    startup = []
    startup << "options=" + h[:options] if h[:options].to_s != ""
    startup << "application_name=" + app if app != ""
    got = "host=[" + c.host + "] port=[" + c.port.to_s + "] user=[" + c.user + "] dbname=[" + c.db +
      "] password=[" + c.pass.to_s + "] startup=[" + startup.join(",") + "]"
    c.finish
  rescue PG::ConnectionBad => e
    # A unix socket fails at once; its path names the host and port.
    m = e.message.match(/socket "(.*)\/\.s\.PGSQL\.(\d+)"/)
    got = m ? "host=[" + m[1] + "] port=[" + m[2] + "]" : "error"
    want = want[0, got.length] if m
  ensure
    ENV.replace(saved)
  end
  oracle_check("resolve", input + " / " + CONNINFO_RESOLVE[i + 1], want, got.gsub("[" + os_user + "]", "[<os user>]"))
  i += 3
end

# PG.connect's string-plus-keywords forms (test/conninfo_test.rb, keyword cases).
# An empty string stands for no string: PG.connect(**settings).
def libpq_args(conninfo, settings)
  args = conninfo == "" ? [settings] : [conninfo, settings]
  libpq_parse(PG::Connection.parse_connect_args(*args))
end
# PG.connect(hash): the gem takes a positional Hash alone, not with keywords.
oracle_check("args", "{\"host\" => \"a\", port: 1}", "host=[a] port=[1]",
  libpq_parse(PG::Connection.parse_connect_args({"host" => "a", port: 1})))
[
  ["postgresql://h/d?application_name=a", {application_name: "b", port: 5440},
   "dbname=[d] host=[h] port=[5440] application_name=[b]"],
  ["", {host: "db", port: 5432, dbname: "app", user: "u", password: "p w'\\x"},
   "user=[u] password=[p w'\\x] dbname=[app] host=[db] port=[5432]"],
  ["/var/run/postgresql", {}, "host=[/var/run/postgresql]"],
  ["db.internal", {dbname: "app"}, "dbname=[app] host=[db.internal]"],
  ["host=a", {host: nil}, "host=[]"],
  ["host=a", {"host" => "b"}, "host=[b]"],
  ["", {requiressl: 1}, "sslmode=[require]"],
  ["", {bogus: 1}, "error"],
].each do |conninfo, settings, want|
  oracle_check("args", conninfo + " " + settings.inspect, want, libpq_args(conninfo, settings))
end

puts "conninfo oracle: " + ($checked - $failed).to_s + "/" + $checked.to_s + " cases match libpq " + PG.library_version.to_s
exit($failed == 0 ? 0 : 1)
