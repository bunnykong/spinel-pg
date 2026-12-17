# SCRAM-SHA-256 against a real PostgreSQL: initdb with scram auth and a
# password file, connect over TCP (host auth = scram), verify a wrong
# password is rejected and the right one lands queries. Spinel-only
# (committed snapshot).
require "pp"
require "pg"
require_relative "support/local_server"

class LiveBox
  def initialize(conn)
    @conn = conn
  end
end

module ScramShell
  ffi_func :sp_net_shell_capture, [:str, :int], :binstr
end

def scram_connect_retry(port, db, user, password)
  attempts = 0
  while true
    begin
      c = PG.connect("127.0.0.1", port, db, user, password)   # matz/spinel#1775
      return c
    rescue => e
      # auth failures are terminal, not startup lag
      if e.message.include?("authentication failed")
        raise e.message
      end
      attempts = attempts + 1
      if attempts > 50
        raise "scram live: postgres did not come up on " + port.to_s
      end
      ScramShell.sp_net_shell_capture("sleep 0.2", 16)
    end
  end
end

DIR = "/tmp/spinel-pg-live-scram"
ScramShell.sp_net_shell_capture("pg_ctl -D " + DIR + " stop -m immediate 2>/dev/null; rm -rf " + DIR, 512)
ScramShell.sp_net_shell_capture("echo 's3kr1t-pw' > /tmp/spinel-pg-pwfile && initdb -D " + DIR + " -U scram_user --auth=scram-sha-256 --pwfile=/tmp/spinel-pg-pwfile -N 2>&1 | tail -1", 512)
ScramShell.sp_net_shell_capture("pg_ctl -D " + DIR + " -o '-p 16451 -c listen_addresses=127.0.0.1 -c unix_socket_directories=" + DIR + "' -l " + DIR + "/log start 2>&1 | tail -1", 512)

c = scram_connect_retry(16451, "postgres", "scram_user", "s3kr1t-pw")
puts "scram_auth   " + c.ready?.to_s
ins = c.inspect
pins = c.pretty_inspect
pp_out = +""
PP.pp(c, pp_out)
box_pins = LiveBox.new(c).pretty_inspect
puts "inspect_open " + (ins.start_with?("#<PgClientCore:") &&
                        ins.end_with?(" host=127.0.0.1 port=16451 user=scram_user dbname=postgres>") &&
                        !ins.include?("s3kr1t-pw") && !c.to_s.include?("s3kr1t-pw") &&
                        pins == ins + "\n" && pp_out == ins + "\n" &&
                        !box_pins.include?("s3kr1t-pw") && !box_pins.include?("@password")).to_s
puts "marshal_open " + (!Marshal.dump(c).include?("s3kr1t-pw")).to_s

r = c.exec("SELECT current_user")
puts "current_user " + r.getvalue(0, 0).to_s
r = c.exec("SELECT 7 * 6")
puts "query        " + r.getvalue(0, 0).to_s
c.close
puts "inspect_done " + (c.inspect.end_with?(" finished>") &&
                        c.pretty_inspect == c.inspect + "\n" &&
                        !c.inspect.include?("s3kr1t-pw") && !c.to_s.include?("s3kr1t-pw")).to_s
puts "marshal_done " + (!Marshal.dump(c).include?("s3kr1t-pw")).to_s

u = PG.connect(DIR, 16451, "postgres", "scram_user", "s3kr1t-pw")
u_ins = u.inspect
puts "inspect_unix " + (u_ins.start_with?("#<PgClientCore:") &&
                        u_ins.end_with?(" host=" + DIR + " port=16451 user=scram_user dbname=postgres>") &&
                        u.pretty_inspect == u_ins + "\n" &&
                        !u_ins.include?("s3kr1t-pw") && !u.to_s.include?("s3kr1t-pw")).to_s
u.close

# wrong password: the server must reject the proof without echoing the password
rejected = false
err_clean = false
begin
  PG.connect("127.0.0.1", 16451, "postgres", "scram_user", "wrong-pw")
rescue PG::InvalidPassword => e
  rejected = e.message.include?("authentication failed")
  err_clean = !e.message.include?("wrong-pw") && !e.to_s.include?("wrong-pw") &&
              !e.inspect.include?("wrong-pw") && !e.pretty_inspect.include?("wrong-pw")
end
puts "bad_pw       " + rejected.to_s
puts "bad_pw_clean " + err_clean.to_s

unreach_clean = false
begin
  PG.connect("127.0.0.1", 16459, "postgres", "scram_user", "unreach-pw")
rescue PG::ConnectionBad => e
  unreach_clean = !e.message.include?("unreach-pw") && !e.to_s.include?("unreach-pw") &&
                  !e.inspect.include?("unreach-pw") && !e.pretty_inspect.include?("unreach-pw")
end
puts "unreach_cln  " + unreach_clean.to_s

t0 = PgTransport.new("127.0.0.1", 16451)
fd0 = t0.fd
t_ins = t0.inspect
puts "transport_in " + (t_ins.start_with?("#<PgTransport:") &&
                        t_ins.include?(" host=127.0.0.1 port=16451 fd=" + fd0.to_s + ">") &&
                        t0.pretty_inspect == t_ins + "\n" &&
                        !t_ins.include?("s3kr1t-pw") && !t0.to_s.include?("s3kr1t-pw")).to_s
t0.close
ta = PgTransport.allocate
puts "transport_dn " + (t0.inspect.end_with?(" finished>") &&
                        t0.pretty_inspect == t0.inspect + "\n" &&
                        ta.inspect.end_with?(" finished>") &&
                        ta.pretty_inspect == ta.inspect + "\n").to_s
pw_failed = 0
5.times do
  begin
    PG.connect("127.0.0.1", 16451, "postgres", "scram_user", "wrong-pw")
  rescue PG::InvalidPassword
    pw_failed = pw_failed + 1
  end
end
t1 = PgTransport.new("127.0.0.1", 16451)
fd1 = t1.fd
t1.close
puts "bad_pw_fd    " + (pw_failed == 5 && fd1 == fd0).to_s

ScramShell.sp_net_shell_capture("pg_ctl -D " + DIR + " stop -m immediate 2>&1 | tail -1; rm -rf " + DIR + " /tmp/spinel-pg-pwfile", 512)
puts "done"
