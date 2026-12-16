# Zero-column DataRow results on real PostgreSQL; a committed Spinel
# snapshot whose expected output matches pg 1.6.3 on libpq 18.
# Owns a throwaway UTF8/C-locale trust server on a private port.
require "pg"
require_relative "support/local_server"

module ZeroColShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

def zc_observe(label, r)
  puts label + " ntuples=" + r.ntuples.to_s + " nfields=" + r.nfields.to_s +
       " fields=" + r.fields.length.to_s + " status=" + r.cmd_status +
       " tuples=" + r.cmd_tuples.to_s
end

def zc_err_gv(label, r, row, col)
  begin
    r.getvalue(row, col)
    puts label + " no_raise"
  rescue ArgumentError => e
    puts label + " " + e.message
  end
end

def zc_err_ft(label, r, col)
  begin
    r.ftype(col)
    puts label + " no_raise"
  rescue ArgumentError => e
    puts label + " " + e.message
  end
end

DIR = "/tmp/spinel-pg-live-zero-col"
STOP = "pg_ctl -D " + DIR + " stop -m immediate >/dev/null 2>&1; " +
       "pg_ctl -D " + DIR + " status >/dev/null 2>&1; s=$?; " +
       "if [ $s -eq 3 ] || [ $s -eq 4 ]; then rm -rf " + DIR + " 2>/dev/null && echo zc-stopped; fi"
ZeroColShell.sp_net_shell_capture(STOP, 32)
up = ZeroColShell.sp_net_shell_capture(
  "if ! out=$(initdb -D " + DIR + " -U spinel_test --auth=trust -E UTF8 --locale=C -N 2>&1); then echo \"$out\" | tail -5; " +
  "elif pg_ctl -D " + DIR + " -o '-p 16462 -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR + "'" +
  " -l " + DIR + "/log -w start >/dev/null 2>&1; then echo zc-started; else tail -5 " + DIR + "/log; fi", 4096)
if !up.to_s.include?("zc-started")
  ZeroColShell.sp_net_shell_capture(STOP, 32)
  raise "live: postgres did not start on 16462\n" + up.to_s
end

begin
  c = PG.connect("127.0.0.1", 16462, "postgres", "spinel_test", "")
  r3 = c.exec("SELECT FROM generate_series(1, 3)")
  zc_observe("exec_3", r3)
  zc_err_gv("exec_3_gv00", r3, 0, 0)
  zc_err_gv("exec_3_gv30", r3, 3, 0)
  zc_err_ft("exec_3_ft0", r3, 0)

  r0 = c.exec("SELECT FROM generate_series(1, 0)")
  zc_observe("exec_0", r0)

  rp = c.exec_params("SELECT FROM generate_series(1, $1::int)", ["3"])
  zc_observe("params_3", rp)

  c.prepare("zc_stmt", "SELECT FROM generate_series(1, $1::int)")
  rx = c.exec_prepared("zc_stmt", ["3"])
  zc_observe("prep_3", rx)
  c.close_prepared("zc_stmt")

  rm1 = c.exec("SELECT FROM generate_series(1, 3); SELECT 1 AS a")
  zc_observe("multi_after", rm1)
  puts "multi_after_val " + rm1.getvalue(0, 0).to_s

  rm2 = c.exec("SELECT 1 AS a; SELECT FROM generate_series(1, 3)")
  zc_observe("multi_to", rm2)
  c.close
ensure
  down = ZeroColShell.sp_net_shell_capture(STOP, 32)
  raise "live: teardown failed" unless down.to_s.include?("zc-stopped")
end
puts "done"
