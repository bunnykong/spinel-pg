# MERGE command status and tuple counts. Needs PostgreSQL 15 or newer.
require "pg"
require_relative "support/local_server"
require_relative "support/cmd_tuples_cases"

module MergeShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

DIR = "/tmp/spinel-pg-live-merge"
STOP = "pg_ctl -D " + DIR + " stop -m immediate >/dev/null 2>&1; " +
       "pg_ctl -D " + DIR + " status >/dev/null 2>&1; s=$?; " +
       "if [ $s -eq 3 ] || [ $s -eq 4 ]; then rm -rf " + DIR + " 2>/dev/null && echo merge-stopped; fi"
MergeShell.sp_net_shell_capture(STOP, 32)
up = MergeShell.sp_net_shell_capture(
  "if ! out=$(initdb -D " + DIR + " -U spinel_test --auth=trust -E UTF8 --locale=C -N 2>&1); then echo \"$out\" | tail -5; " +
  "elif pg_ctl -D " + DIR + " -o '-p 16457 -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR + "'" +
  " -l " + DIR + "/log -w start >/dev/null 2>&1; then echo merge-started; else tail -5 " + DIR + "/log; fi", 4096)
if !up.to_s.include?("merge-started")
  MergeShell.sp_net_shell_capture(STOP, 32)
  raise "live: postgres did not start on 16457\n" + up.to_s
end

begin
  client = PG.connect("127.0.0.1", 16457, "postgres", "spinel_test", "")
  run_live_merge_cmd_tuples(client, true)
  client.close
ensure
  down = MergeShell.sp_net_shell_capture(STOP, 32)
  raise "live: teardown failed" unless down.to_s.include?("merge-stopped")
end
puts "done"
