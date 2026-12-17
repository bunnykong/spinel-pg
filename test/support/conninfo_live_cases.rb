# Connecting by URL, conninfo, keywords and PG* variables, against a
# server with SCRAM auth listening on 127.0.0.1, ::1 and a unix socket
# in `dir`, whose TimeZone is Etc/UTC. test/live_conninfo_test.rb runs
# it on Spinel. The pg gem
# prints the same lines (load the gem, not this package):
#
#   ruby -e 'require "pg"; require "./test/support/conninfo_live_cases"
#            run_live_conninfo(port, dir, password, password_in_uri)'
#
# Only placeholder passwords. A refusal prints "refused": the classes
# differ for auth failures (see README, Server errors).
require_relative "conninfo_cases"

# Every PG* variable is cleared first, so none inherited (an empty
# PGCHANNELBINDING, which libpq 18 refuses) changes what connects.
def live_clear_env
  ENV.keys.each { |n| ENV.delete(n) if n.start_with?("PG") }
end

def live_show(label, c)
  app = c.exec("SHOW application_name").getvalue(0, 0).to_s
  tz = c.exec("SHOW TimeZone").getvalue(0, 0).to_s
  path = c.exec("SHOW search_path").getvalue(0, 0).to_s
  addr = c.exec("SELECT coalesce(host(inet_server_addr()), 'unix'), current_user, current_database()")
  puts label + " app=" + app + " tz=" + tz + " search_path=" + path + " via=" + addr.getvalue(0, 0).to_s +
    " user=" + addr.getvalue(0, 1).to_s + " db=" + addr.getvalue(0, 2).to_s
  c.close
end

def live_try(label, conninfo)
  begin
    c = PG.connect(conninfo)
    live_show(label, c)
  rescue PG::Error
    puts label + " refused"
  end
end

def live_ssl_keywords(label, input, settings)
  c = PG.connect(input, **settings)
  puts label + " ssl=" + c.exec("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()").getvalue(0, 0).to_s
  c.close
rescue PG::ConnectionBad => e
  raise unless e.message.include?("TLS is not implemented") || e.message.include?("server does not support SSL")
  puts label + " refused"
end

def run_live_conninfo(port, dir, password, password_in_uri)
  live_clear_env
  p = port.to_s
  creds = "spinel_test:" + password_in_uri + "@"

  live_try("tcp_url     ", "postgresql://" + creds + "127.0.0.1:" + p + "/postgres?application_name=web" +
    "&options=-c%20TimeZone%3DPacific/Chatham%20-c%20search_path%3Dapp,public")
  live_try("ipv6_url    ", "postgres://" + creds + "[::1]:" + p + "/postgres?application_name=v6")
  live_try("unix_query  ", "postgresql:///postgres?host=" + dir + "&port=" + p + "&user=spinel_test" +
    "&password=" + password_in_uri + "&application_name=sock&options=-c%20TimeZone%3DUTC")
  live_try("unix_netloc ", "postgresql://" + creds + dir.gsub("/", "%2F") + ":" + p + "/postgres?application_name=netloc")
  live_try("conninfo    ", "host=127.0.0.1 port=" + p + " dbname=postgres user=spinel_test password='" +
    password + "' application_name='kv app' options='-c TimeZone=Asia/Kolkata'")

  c = PG.connect(host: dir, port: port, dbname: "postgres", user: "spinel_test", password: password, application_name: "kw")
  live_show("keywords    ", c)
  c = PG.connect({"host" => "127.0.0.1", "port" => port, "dbname" => "postgres", "user" => "spinel_test",
    "password" => password, "application_name" => "hash"})
  live_show("hash_arg    ", c)
  c = PG.connect("host=127.0.0.1 port=" + p, {"dbname" => "postgres", "user" => "spinel_test",
    "password" => password, "application_name" => "strhash"})
  live_show("str_and_hash", c)
  c = PG.connect("127.0.0.1", port, nil, nil, {dbname: "postgres", user: "spinel_test",
    password: password, application_name: "fourhash"})
  live_show("four_hash   ", c)
  c = PG.connect("postgresql://" + creds + "127.0.0.1:" + p + "/postgres?application_name=web",
    application_name: "override", options: "-c TimeZone=UTC")
  live_show("str_and_kw  ", c)

  ENV["PGHOST"] = dir
  ENV["PGPORT"] = p
  ENV["PGUSER"] = "spinel_test"
  ENV["PGPASSWORD"] = password
  ENV["PGDATABASE"] = "postgres"
  ENV["PGAPPNAME"] = "envapp"
  ENV["PGOPTIONS"] = "-c TimeZone=America/Lima"
  c = PG.connect
  live_show("env_only    ", c)
  live_try("env_and_url ", "postgresql://127.0.0.1/?application_name=url")
  c = PG.connect(dir)
  live_show("env_host_arg", c)
  c = PG.connect(fallback_application_name: "fb")
  live_show("env_over_fb ", c)
  ENV.delete("PGAPPNAME")
  c = PG.connect(fallback_application_name: "fb")
  live_show("fb_only     ", c)

  ENV["PGAPPNAME"] = "envapp"
  live_show("two_args    ", PG.connect("127.0.0.1", port))
  live_show("str_port    ", PG.connect("127.0.0.1", p))
  puts "block        " + PG.connect("127.0.0.1", port) { |conn| conn.exec("SELECT 6 * 7").getvalue(0, 0).to_s }
  live_try("nil_arg     ", nil)
  live_try("empty_arg   ", "")
  live_try("app_empty   ", "postgresql://127.0.0.1/?application_name=&fallback_application_name=fb")
  ENV["PGAPPNAME"] = ""
  live_try("env_app_none", "postgresql://127.0.0.1/?fallback_application_name=fb")
  ENV["PGAPPNAME"] = "envapp"
  ENV["PGSSLMODE"] = "require"
  live_try("ssl_empty   ", "postgresql://127.0.0.1/?sslmode=")
  begin
    live_show("ssl_nil_kw  ", PG.connect(host: "127.0.0.1", sslmode: nil))
  rescue PG::Error
    puts "ssl_nil_kw   refused"
  end
  ENV.delete("PGSSLMODE")
  live_try("padded_port ", "host=127.0.0.1 port=' +00" + p + " ' application_name=pad")
  live_try("hostaddr_dns", "hostaddr=localhost")

  ENV["PGPASSWORD"] = "wrong-placeholder"
  live_try("url_pw_wins ", "postgresql://" + creds + "127.0.0.1:" + p + "/postgres?application_name=pw")
  live_try("env_pw_wrong", "postgresql://spinel_test@127.0.0.1:" + p + "/postgres")
  live_clear_env

  ["disable", "allow", "prefer", "require"].each do |mode|
    live_try("sslmode_" + mode.ljust(7), "postgresql://" + creds + "127.0.0.1:" + p + "/postgres?application_name=" + mode + "&sslmode=" + mode)
  end
  # The server has SSL off. The merged options require TLS for the
  # first call and prefer it for the second.
  url = "postgres://" + creds + "127.0.0.1:" + p + "/postgres"
  begin
    live_show("mixed_url   ", PG.connect(url + "?sslmode=require", requiressl: "1", sslmode: "disable"))
  rescue PG::ConnectionBad
    puts "mixed_url    refused"
  end
  s = "host=127.0.0.1 port=" + p + " dbname=postgres user=spinel_test password='" + password + "'"
  c = PG.connect(s + " sslmode=disable", requiressl: "0", sslmode: "require")
  puts "mixed_pairs  ssl=" + c.exec("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()").getvalue(0, 0).to_s
  c.close
  # The same inputs with an indifferent Hash forwarded as keywords.
  a = CiStringKeys.new.update("requiressl" => "0", "sslmode" => "require")
  b = CiStringKeys.new.update("requiressl" => "1", "sslmode" => "disable")
  live_ssl_keywords("string_pairs", s + " sslmode=disable", a)
  live_ssl_keywords("string_url  ", url + "?sslmode=require", b)
  ENV["PGREQUIRESSL"] = "1"
  live_ssl_keywords("string_env  ", url + "?sslmode=require", a)
  ENV.delete("PGREQUIRESSL")
  live_try("wrong_pw    ", "postgresql://spinel_test:wrong-placeholder@127.0.0.1:" + p + "/postgres")
end
