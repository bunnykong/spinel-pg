# Connection settings against a real PostgreSQL, spinel-only (committed
# snapshot; the ffi graph can't load under CRuby). The test owns its
# instance: initdb with SCRAM auth into a throwaway dir, a private port
# on 127.0.0.1 and ::1, and a unix socket in the dir; torn down at the
# end. Needs initdb/pg_ctl/postgres on PATH. The shared cases print
# what the pg gem prints for them (test/support/conninfo_live_cases.rb).
require "pg"
require_relative "support/conninfo_live_cases"

module CiShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

DIR = "/tmp/spinel-pg-live-conninfo"
PORT = 16461
PW = "test+pw/1@x"
PW_URI = "test+pw%2F1%40x"

CiShell.sp_net_shell_capture("pg_ctl -D " + DIR + " stop -m immediate 2>/dev/null; rm -rf " + DIR, 512)
begin
  up = CiShell.sp_net_shell_capture(
    "printf '%s\\n' '" + PW + "' > " + DIR + ".pw && " +
    "if ! out=$(initdb -D " + DIR + " -U spinel_test --auth=scram-sha-256 --pwfile=" + DIR + ".pw -E UTF8 --locale=C -N 2>&1); then echo \"$out\" | tail -5; " +
    "elif pg_ctl -D " + DIR + " -o '-p " + PORT.to_s + " -c listen_addresses=127.0.0.1,::1 -c TimeZone=Etc/UTC -c unix_socket_directories=" + DIR + "'" +
    " -l " + DIR + "/log -w start >/dev/null 2>&1; then echo up; else tail -5 " + DIR + "/log; fi; rm -f " + DIR + ".pw", 4096)
  if up.strip != "up"
    raise "live: postgres did not start on " + PORT.to_s + "\n" + up.to_s
  end

  run_live_conninfo(PORT, DIR, PW, PW_URI)

  # Spinel-pg only: the positional form, and what is refused before any
  # socket opens (libpq would try these).
  ENV["PGREQUIRESSL"] = "1"
  live_try("requiressl  ", "postgresql://spinel_test:" + PW_URI + "@127.0.0.1:" + PORT.to_s + "/postgres")
  ENV.delete("PGREQUIRESSL")
  ["PGREQUIRESSL", "PGSSLMODE"].each do |key|
    ENV[key] = key == "PGREQUIRESSL" ? "1" : "verify-full"
    msg = ""
    begin
      PG.connect("127.0.0.1", PORT, "postgres", "spinel_test", PW).close
    rescue PG::ConnectionBad => e
      msg = e.message
    end
    puts "five_refused " + key + " " + msg.include?("TLS is not implemented").to_s
    ENV.delete(key)
  end
  # PGSSLMODE wins. The other environment settings still have no effect.
  ENV["PGSSLMODE"] = "disable"
  ENV["PGREQUIRESSL"] = "1"
  ENV["PGAPPNAME"] = "ignored"
  ENV["PGSERVICE"] = "ignored"
  c = PG.connect("127.0.0.1", PORT, "postgres", "spinel_test", PW)
  puts "positional   " + c.exec("SELECT current_user").getvalue(0, 0).to_s + " app=" + c.exec("SHOW application_name").getvalue(0, 0).to_s
  c.close
  live_clear_env
  c = PG.connect("127.0.0.1", PORT, "postgres", "spinel_test", PW, application_name: "five")
  puts "five_and_kw  app=" + c.exec("SHOW application_name").getvalue(0, 0).to_s
  c.close
  last = nil
  v = PG.connect("127.0.0.1", PORT.to_s, "postgres", "spinel_test", PW) { |conn| last = conn; conn.ready? }
  puts "block_closes " + (v && !last.nil? && last.transaction_status == PG::PQTRANS_UNKNOWN).to_s
  raised = ""
  begin
    PG.connect("127.0.0.1", PORT, "postgres", "spinel_test", PW) { |conn| last = conn; conn.exec("SELECT 1/0") }
  rescue PG::Error => e
    raised = e.class.to_s
  end
  puts "block_raises " + raised + " closed=" + (last.transaction_status == PG::PQTRANS_UNKNOWN).to_s
  c = PG.connect(host: "127.0.0.1", port: PORT, dbname: "postgres", user: "spinel_test", password: PW,
    options: "-c client_encoding=utf-8 -c application_name=client_encoding_probe")
  puts "options_utf8 " + c.exec("SHOW client_encoding").getvalue(0, 0).to_s + " app=" + c.exec("SHOW application_name").getvalue(0, 0).to_s
  c.close
  ["sslmode=require", "sslmode=verify-full", "host=127.0.0.1,localhost", "passfile=/nonexistent", "service=none",
   "options='-c client_encoding=LATIN1'"].each do |s|
    msg = ""
    begin
      PG.connect("host=127.0.0.1 port=" + PORT.to_s + " user=spinel_test password='" + PW + "' " + s)
    rescue PG::ConnectionBad => e
      msg = e.message
    end
    puts "refused      " + s + " " + (msg.start_with?("pg: ") && !msg.include?(PW)).to_s
  end
ensure
  CiShell.sp_net_shell_capture("pg_ctl -D " + DIR + " stop -m immediate 2>&1 | tail -1; rm -rf " + DIR, 512)
end
