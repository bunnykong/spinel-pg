# MERGE ... RETURNING command status and tuple count. Needs PostgreSQL 17 or
# newer and reports a skip on an older server.
require "pg"
require_relative "support/local_server"
require_relative "support/cmd_tuples_cases"

module ReturningShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

major = ReturningShell.sp_net_shell_capture("postgres -V 2>&1", 256).to_s.split(") ")[1].to_s.to_i
if major == 0
  raise "live: postgres -V did not print a version"
end
if major < 17
  puts "MERGE ... RETURNING needs PostgreSQL 17, found " + major.to_s
  exit 77
end

DIR = "/tmp/spinel-pg-live-returning"
STOP = "pg_ctl -D " + DIR + " stop -m immediate >/dev/null 2>&1; " +
       "pg_ctl -D " + DIR + " status >/dev/null 2>&1; s=$?; " +
       "if [ $s -eq 3 ] || [ $s -eq 4 ]; then rm -rf " + DIR + " 2>/dev/null && echo returning-stopped; fi"
ReturningShell.sp_net_shell_capture(STOP, 32)
up = ReturningShell.sp_net_shell_capture(
  "if ! out=$(initdb -D " + DIR + " -U spinel_test --auth=trust -E UTF8 --locale=C -N 2>&1); then echo \"$out\" | tail -5; " +
  "elif pg_ctl -D " + DIR + " -o '-p 16455 -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR + "'" +
  " -l " + DIR + "/log -w start >/dev/null 2>&1; then echo returning-started; else tail -5 " + DIR + "/log; fi", 4096)
if !up.to_s.include?("returning-started")
  ReturningShell.sp_net_shell_capture(STOP, 32)
  raise "live: postgres did not start on 16455\n" + up.to_s
end

begin
  client = PG.connect("127.0.0.1", 16455, "postgres", "spinel_test", "")
  run_live_returning_cmd_tuples(client, true)
  client.close
ensure
  down = ReturningShell.sp_net_shell_capture(STOP, 32)
  raise "live: teardown failed" unless down.to_s.include?("returning-stopped")
end
puts "done"
