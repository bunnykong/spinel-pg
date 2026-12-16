# Command status and tuple counts on real PostgreSQL; a committed Spinel
# snapshot. Owns a throwaway UTF8/C-locale trust server on a private port.
require "pg"
require_relative "support/local_server"
require_relative "support/cmd_tuples_cases"

module CmdTuplesShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

DIR = "/tmp/spinel-pg-live-cmd-tuples"
STOP = "pg_ctl -D " + DIR + " stop -m immediate >/dev/null 2>&1; " +
       "pg_ctl -D " + DIR + " status >/dev/null 2>&1; s=$?; " +
       "if [ $s -eq 3 ] || [ $s -eq 4 ]; then rm -rf " + DIR + " 2>/dev/null && echo ct-stopped; fi"
CmdTuplesShell.sp_net_shell_capture(STOP, 32)
up = CmdTuplesShell.sp_net_shell_capture(
  "if ! out=$(initdb -D " + DIR + " -U spinel_test --auth=trust -E UTF8 --locale=C -N 2>&1); then echo \"$out\" | tail -5; " +
  "elif pg_ctl -D " + DIR + " -o '-p 16456 -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR + "'" +
  " -l " + DIR + "/log -w start >/dev/null 2>&1; then echo ct-started; else tail -5 " + DIR + "/log; fi", 4096)
if !up.to_s.include?("ct-started")
  CmdTuplesShell.sp_net_shell_capture(STOP, 32)
  raise "live: postgres did not start on 16456\n" + up.to_s
end

begin
  client = PG.connect("127.0.0.1", 16456, "postgres", "spinel_test", "")
  run_live_cmd_tuples(client, DIR + "/copy.tsv", true)
  closed = client.close_prepared("ct_ins")
  ct_live_observe("prep:close_prepared", closed, true)
  client.close
ensure
  down = CmdTuplesShell.sp_net_shell_capture(STOP, 32)
  raise "live: teardown failed" unless down.to_s.include?("ct-stopped")
end
puts "done"
