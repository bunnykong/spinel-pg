# COPY refusal against a real PostgreSQL; a committed Spinel snapshot.
# Like the other live lanes, owns a throwaway UTF8/C-locale trust server.
require "pg"
require_relative "support/copy_cases"

module CopyShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

DIR = "/tmp/spinel-pg-live-copy"
STOP = "pg_ctl -D " + DIR + " stop -m immediate >/dev/null 2>&1; " +
       "pg_ctl -D " + DIR + " status >/dev/null 2>&1; s=$?; " +
       "if [ $s -eq 3 ] || [ $s -eq 4 ]; then rm -rf " + DIR + " 2>/dev/null && echo copy-stopped; fi"
CopyShell.sp_net_shell_capture(STOP, 32)
up = CopyShell.sp_net_shell_capture(
  "if ! out=$(initdb -D " + DIR + " -U spinel_test --auth=trust -E UTF8 --locale=C -N 2>&1); then echo \"$out\" | tail -5; " +
  "elif pg_ctl -D " + DIR + " -o '-p 16455 -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR + "'" +
  " -l " + DIR + "/log -w start >/dev/null 2>&1; then echo copy-started; else tail -5 " + DIR + "/log; fi", 4096)
if !up.to_s.include?("copy-started")
  CopyShell.sp_net_shell_capture(STOP, 32)
  raise "live: postgres did not start on 16455\n" + up.to_s
end

begin
  client = PG.connect("127.0.0.1", 16455, "postgres", "spinel_test", "")
  run_live_copy(client)
  client.close
  log = CopyShell.sp_net_shell_capture("grep -c 'COPY from stdin failed: COPY FROM STDIN is not supported' " + DIR + "/log", 64)
  live_copy_check("server_log_copy_fail", log.to_s.strip.to_i >= 7)
ensure
  down = CopyShell.sp_net_shell_capture(STOP, 32)
  raise "live: teardown failed" unless down.to_s.include?("copy-stopped")
end
puts "done"
