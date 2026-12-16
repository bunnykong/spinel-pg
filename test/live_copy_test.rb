# COPY refusal against a real PostgreSQL; a committed Spinel snapshot.
# Allocates a unique throwaway run directory, per-run SCRAM password, and
# ephemeral port (retrying only on a confirmed bind collision), and tears down
# only the cluster it created.
require "socket"
require "tmpdir"
require "pg"
require_relative "support/local_server"
require_relative "support/copy_cases"

module CopyShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

def copy_free_port
  srv = TCPServer.new("127.0.0.1", 0)
  port = srv.addr[1]
  srv.close
  port
end

DIR = Dir.mktmpdir("spinel-pg-copy-", "/tmp")
DATA_DIR = DIR + "/data"
STOP = "pg_ctl -D " + DATA_DIR + " stop -m immediate >/dev/null 2>&1; " +
       "pg_ctl -D " + DATA_DIR + " status >/dev/null 2>&1; s=$?; " +
       "if [ $s -eq 3 ] || [ $s -eq 4 ]; then rm -rf " + DIR + " 2>/dev/null && echo copy-stopped; fi"
pg_started = false

begin
  pw = PgRand.sp_crypto_random_b64url(18)
  pwfile = DIR + "/pwfile"
  begin
    File.write(pwfile, pw + "\n")
    File.chmod(0600, pwfile)
    init_out = CopyShell.sp_net_shell_capture(
      "if out=$(initdb -D " + DATA_DIR + " -U spinel_test --auth=scram-sha-256 --pwfile=" + pwfile +
      " -E UTF8 --locale=C -N 2>&1); then echo copy-init; else echo \"$out\" | tail -5; fi", 4096)
    if !init_out.to_s.include?("copy-init")
      raise "live: initdb failed\n" + init_out.to_s
    end
  ensure
    if File.exist?(pwfile)
      File.delete(pwfile)
    end
  end

  port = 0
  started = false
  attempt = 0
  last_log = ""
  log_path = DIR + "/log"
  while attempt < 5
    attempt = attempt + 1
    port = copy_free_port
    if File.exist?(log_path)
      File.delete(log_path)
    end
    pg_started = true
    up = CopyShell.sp_net_shell_capture(
      "if pg_ctl -D " + DATA_DIR + " -o '-p " + port.to_s + " -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR +
      " -c log_error_verbosity=verbose' -l " + log_path + " -w start >/dev/null 2>&1; then echo copy-started; fi", 256)
    if up.to_s.include?("copy-started")
      started = true
      break
    end
    last_log = File.exist?(log_path) ? File.read(log_path) : ""
    if !(last_log.include?("could not bind") && last_log.include?("Address already in use"))
      raise "live: postgres did not start on " + port.to_s + "\n" + last_log
    end
  end
  if !started
    raise "live: postgres could not bind a port after 5 attempts\n" + last_log
  end

  client = PG.connect("127.0.0.1", port, "postgres", "spinel_test", pw)
  run_live_copy(client)
  client.close

  # Count only CopyFail aborts emitted by PostgreSQL's CopyGetData handler so
  # the copy_spoof trigger's matching message (exec_stmt_raise) cannot count.
  seen_copy_fail = false
  copy_fail_logged = 0
  File.read(log_path).each_line do |line|
    if line.include?("ERROR:  57014: COPY from stdin failed: COPY FROM STDIN is not supported [copyfail:")
      seen_copy_fail = true
    elsif seen_copy_fail && line.include?("LOCATION:  CopyGetData, copyfromparse.c:")
      copy_fail_logged = copy_fail_logged + 1
      seen_copy_fail = false
    elsif line.include?("ERROR:")
      seen_copy_fail = false
    end
  end
  live_copy_check("server_log_copy_fail", copy_fail_logged == 9)
ensure
  if pg_started
    down = CopyShell.sp_net_shell_capture(STOP, 32)
    raise "live: teardown failed" unless down.to_s.include?("copy-stopped")
  elsif File.exist?(DIR)
    CopyShell.sp_net_shell_capture("rm -rf " + DIR + " 2>/dev/null", 32)
  end
end
puts "done"
