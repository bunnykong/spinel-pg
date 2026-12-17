# Checks test/support/conninfo_cases.rb and the keyword cases of
# test/conninfo_test.rb against libpq itself, through the pg gem, on
# CRuby. It loads the gem, not this package:
#
#   ruby test/support/conninfo_oracle.rb
#   ruby test/support/conninfo_oracle.rb --active-support  # also check Rails Hash subclasses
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
env_names << "PGREQUIRESSL"

# PQconninfoParse doesn't apply environment defaults. Read sslmode
# from the connection, as a string option, a keyword and a host argument.
def oracle_sslmode(forms, vars, mode, env_names, keywords: nil)
  saved = ENV.to_h
  env_names.each { |n| ENV.delete(n) }
  ENV["PGPASSFILE"] = "/nonexistent/conninfo-oracle-pgpass"
  ENV["PGHOSTADDR"] = "192.0.2.1"
  conninfo_set_env(vars)
  forms.each do |args|
    begin
      c = keywords ? PG::Connection.connect_start(*args, **keywords) : PG::Connection.connect_start(*args)
      got = c.conninfo_hash[:sslmode]
      c.finish
    rescue PG::ConnectionBad => e
      raise unless e.message.include?("sslmode")
      got = "refused"
    end
    label = args.inspect + (keywords ? " **" + keywords.inspect : "")
    oracle_check("sslmode", label + " / " + vars, mode.empty? ? "prefer" : mode, got)
  end
ensure
  ENV.replace(saved)
end

CONNINFO_SSLMODE.each_slice(3) do |input, vars, mode|
  key, value = input.split("=", 2)
  forms = [[input], [{key => value}]]
  forms << [value, 5432] if key == "host"
  oracle_sslmode(forms, vars, mode, env_names)
end

CONNINFO_SSLMODE_ENVS.each do |vars|
  each_mixed_sslmode do |args, settings, mode|
    oracle_sslmode([args], vars, mode, env_names, keywords: settings.empty? ? nil : settings)
  end
end

if ARGV.include?("--active-support")
  require_relative "conninfo_rails_cases"
  each_rails_sslmode do |input, hash, want, _, legacy_env|
    vars = legacy_env ? "PGREQUIRESSL=" + legacy_env : ""
    oracle_sslmode([[input, hash]], vars, want, env_names)
    oracle_sslmode([[input]], vars, want, env_names, keywords: hash)
  end
end

os_user = Etc.getpwuid.name
i = 0
while i < CONNINFO_RESOLVE.length
  input = CONNINFO_RESOLVE[i]
  want = CONNINFO_RESOLVE[i + 2].gsub("[<os user>]", "[" + os_user + "]")
  saved = ENV.to_h
  env_names.each { |n| ENV.delete(n) }
  ENV["PGPASSFILE"] = "/nonexistent/conninfo-oracle-pgpass"
  conninfo_set_env(CONNINFO_RESOLVE[i + 1])
  # The gem names the program as fallback_application_name unless one is given.
  conninfo = input
  if !input.include?("fallback_application_name")
    conninfo = input.start_with?("postgresql://") ? input + "&fallback_application_name=" : input + " fallback_application_name=''"
  end
  begin
    c = PG::Connection.connect_start(conninfo)
    h = c.conninfo_hash
    # As libpq's startup packet: application_name when given, even "".
    app = h[:application_name].nil? ? h[:fallback_application_name].to_s : h[:application_name]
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
  oracle_check("resolve", input + " / " + CONNINFO_RESOLVE[i + 1], want, got)
  i += 3
end

# Settings libpq refuses: connecting must fail before any socket is used.
i = 0
while i < CONNINFO_REFUSED.length
  input = CONNINFO_REFUSED[i]
  saved = ENV.to_h
  env_names.each { |n| ENV.delete(n) }
  ENV["PGPASSFILE"] = "/nonexistent/conninfo-oracle-pgpass"
  conninfo_set_env(CONNINFO_REFUSED[i + 1])
  got = "accepted"
  begin
    c = PG::Connection.connect_start(input.include?("hostaddr") ? input : input + " hostaddr=192.0.2.1")
    c.finish
  rescue PG::ConnectionBad
    got = "refused"
  ensure
    ENV.replace(saved)
  end
  oracle_check("refused", input + " / " + CONNINFO_REFUSED[i + 1], "refused", got)
  i += 2
end

# PG.connect's argument forms (test/conninfo_test.rb, argument cases), as
# the gem's parse_connect_args reads them. Five positional arguments keep
# this client's own order, so they are not compared.
def libpq_args(args, settings)
  libpq_parse(PG::Connection.parse_connect_args(*args, *(settings.empty? ? [] : [settings])))
end
[
  [["postgresql://h/d?application_name=a"], {application_name: "b", port: 5440},
   "dbname=[d] host=[h] port=[5440] application_name=[b]"],
  [[], {host: "db", port: 5432, dbname: "app", user: "u", password: "p w'\\x"},
   "user=[u] password=[p w'\\x] dbname=[app] host=[db] port=[5432]"],
  [["/var/run/postgresql"], {}, "host=[/var/run/postgresql]"],
  [["db.internal"], {dbname: "app"}, "dbname=[app] host=[db.internal]"],
  [["host=a"], {host: nil}, "host=[]"],
  [["host=a"], {"host" => "b"}, "host=[b]"],
  [[{"host" => "a", port: 1}], {}, "host=[a] port=[1]"],
  [[], {requiressl: 1}, "sslmode=[require]"],
  [[], {bogus: 1}, "error"],
  [[], {}, ""],
  [[nil], {}, "host=[]"],
  [[""], {}, "host=[]"],
  [["db", 5432], {}, "host=[db] port=[5432]"],
  [["db", "5432"], {application_name: "a"}, "host=[db] port=[5432] application_name=[a]"],
  [["db", 5432, "-c x=y"], {}, "host=[db] port=[5432] options=[-c x=y]"],
  [["db", 5432, nil, "tty", "app", "u", "pw"], {}, "user=[u] password=[pw] dbname=[app] host=[db] port=[5432]"],
  [["host=a", {dbname: "b"}], {}, "dbname=[b] host=[a]"],
  [["db", 5432, {port: 6000, sslmode: "require"}], {}, "host=[db] port=[6000] sslmode=[require]"],
  [["db", 5432, nil, nil, {dbname: "x"}], {}, "dbname=[x] host=[db] port=[5432]"],
  [["a", 1, nil, nil, "d", "u", "p", {dbname: "x"}], {}, "user=[u] password=[p] dbname=[x] host=[a] port=[1]"],
  [[nil, {"host" => "h"}], {}, "host=[h]"],
].each do |args, settings, want|
  oracle_check("args", args.inspect + " " + settings.inspect, want, libpq_args(args, settings))
end

puts "conninfo oracle: " + ($checked - $failed).to_s + "/" + $checked.to_s + " cases match libpq " + PG.library_version.to_s
exit($failed == 0 ? 0 : 1)
