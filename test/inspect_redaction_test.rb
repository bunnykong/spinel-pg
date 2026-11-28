# Inspect / to_s / pp / Marshal / error redaction across secret-holding objects — dual-runtime.
require "pp"
require "stringio"
require "pg/wire"
require "pg/scram"
require "pg/client"

class RedactTransport
  def initialize(chunks)
    @chunks = chunks
    @index = 0
    @written = ""
    @fail_writes = false
  end

  def write(data)
    @written = @written + data
    if @fail_writes
      return -1
    end
    data.bytesize
  end

  def read_some(max)
    if @index >= @chunks.length
      return ""
    end
    chunk = @chunks[@index]
    @index = @index + 1
    chunk.b
  end

  def close
    0
  end

  def fail_writes
    @fail_writes = true
  end

  def written
    @written
  end
end

# Like PgTransport, does not keep sent bytes or already-delivered chunks, so
# Marshal.dump tests what PgClientCore and PgWireParser themselves retain.
class DrainingTransport
  def initialize(chunks)
    @chunks = chunks
    @index = 0
  end

  def write(data)
    data.bytesize
  end

  def read_some(max)
    if @index >= @chunks.length
      return ""
    end
    chunk = @chunks[@index]
    @chunks[@index] = ""
    @index = @index + 1
    chunk.b
  end

  def close
    0
  end
end

class RedactWrapper
  def initialize(inner)
    @inner = inner
  end
end

def redact_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def redact_msg(kind, body)
  kind + PgWire.be32(body.bytesize + 4) + body.b
end

def redact_clean?(str, secrets)
  i = 0
  while i < secrets.length
    if str.include?(secrets[i])
      return false
    end
    i = i + 1
  end
  true
end

def capture_pp(obj)
  buf = StringIO.new
  old = $stdout
  $stdout = buf
  begin
    pp obj
  ensure
    $stdout = old
  end
  buf.string
end

def redact_obj_clean?(obj, secrets)
  wrapper = RedactWrapper.new(obj)
  pp_out = +""
  PP.pp(obj, pp_out)
  pp_wrap = +""
  PP.pp(wrapper, pp_wrap)
  strings = [
    obj.inspect,
    obj.to_s,
    "#{obj}",
    [obj].inspect,
    { "obj" => obj }.inspect,
    sprintf("%p", obj),
    wrapper.inspect,
    obj.pretty_inspect,
    [obj].pretty_inspect,
    { "obj" => obj }.pretty_inspect,
    wrapper.pretty_inspect,
    pp_out,
    pp_wrap,
    capture_pp(obj),
    capture_pp([obj]),
    capture_pp({ "obj" => obj }),
    capture_pp(wrapper)
  ]
  i = 0
  while i < strings.length
    if !redact_clean?(strings[i], secrets)
      return false
    end
    i = i + 1
  end
  true
end

def redact_err_clean?(err, secrets)
  strings = [err.message, err.error, err.to_s, err.inspect, err.pretty_inspect]
  i = 0
  while i < strings.length
    if !redact_clean?(strings[i], secrets)
      return false
    end
    i = i + 1
  end
  true
end

NUL = [0].pack("C*")
PW_MARKER = "marker-pw-redact-01"
NONCE_MARKER = "marker-nonce-redact-02"
SALT_B64 = "W22ZaJ0SNY7soEsUEjb6gQ=="
SERVER_FIRST = "r=" + NONCE_MARKER + "srv99,s=" + SALT_B64 + ",i=4096"
CANCEL_KEY = "cancel-secret-redact-03"

# Derive matching SCRAM values so we assert derived proof/signature do not leak either.
salted = PgSha256.pbkdf2(PW_MARKER, PgBase64.decode(SALT_B64), 4096)
server_key = PgSha256.hmac(salted, "Server Key")
auth_msg = "n=,r=" + NONCE_MARKER + "," + SERVER_FIRST + ",c=biws,r=" + NONCE_MARKER + "srv99"
SIG_MARKER = PgBase64.encode(PgSha256.hmac(server_key, auth_msg))
SERVER_FINAL = "v=" + SIG_MARKER

sc_ref = PgScram.new("", PW_MARKER, NONCE_MARKER)
client_final = sc_ref.client_final(SERVER_FIRST)
PROOF_MARKER = PgScram.attr_of(client_final, "p")

SECRETS = [PW_MARKER, NONCE_MARKER, SIG_MARKER, PROOF_MARKER, CANCEL_KEY]

# --- Unconnected PgClientCore (5-arg and 7-arg) -------------------------------

t = RedactTransport.new([])
c5 = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER)
ins5 = c5.inspect
redact_check("client_5arg_clean", redact_obj_clean?(c5, SECRETS))
redact_check("client_5arg_shape",
             ins5.start_with?("#<PgClientCore:") &&
             ins5.end_with?(" user=alice dbname=appdb transaction_status=PQTRANS_UNKNOWN>") &&
             !ins5.include?("host=") && !ins5.include?("port=") &&
             c5.pretty_inspect == ins5 + "\n")

c7 = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
ins7 = c7.inspect
redact_check("client_7arg_clean", redact_obj_clean?(c7, SECRETS))
redact_check("client_7arg_shape",
             ins7.start_with?("#<PgClientCore:") &&
             ins7.end_with?(" host=127.0.0.1 port=5432 user=alice dbname=appdb transaction_status=PQTRANS_UNKNOWN>") &&
             c7.pretty_inspect == ins7 + "\n")

c_unix = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "/tmp/pgsock", 5432)
redact_check("client_unix_shape",
             redact_obj_clean?(c_unix, SECRETS) &&
             c_unix.inspect.include?(" host=/tmp/pgsock port=5432 user=alice dbname=appdb"))

c_empty = PgClientCore.new(t, "", "", PW_MARKER, NONCE_MARKER)
ins_empty = c_empty.inspect
redact_check("client_empty_fields",
             redact_obj_clean?(c_empty, SECRETS) &&
             !ins_empty.include?("user=") && !ins_empty.include?("dbname="))

c_utf8 = PgClientCore.new(t, "üser", "dß", PW_MARKER, NONCE_MARKER)
redact_check("client_utf8_fields",
             redact_obj_clean?(c_utf8, SECRETS) &&
             c_utf8.inspect.include?(" user=üser dbname=dß"))

# --- Cleartext auth: transport recorded password bytes, inspect/pp omit them --

t = RedactTransport.new([
  redact_msg("R", PgWire.be32(3)),
  redact_msg("R", PgWire.be32(0)) + redact_msg("Z", "I")
])
c = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
c.connect!
redact_check("clear_sent_pw", t.written.include?(PW_MARKER))
redact_check("clear_idle_clean", redact_obj_clean?(c, SECRETS))
redact_check("clear_idle_shape",
             c.inspect.start_with?("#<PgClientCore:") &&
             c.inspect.end_with?(" host=127.0.0.1 port=5432 user=alice dbname=appdb>"))

# --- SCRAM auth + transaction states + close ----------------------------------

err_body = "SERROR" + NUL + "C23505" + NUL + "Mduplicate key" + NUL + NUL
t = RedactTransport.new([
  redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
  redact_msg("R", PgWire.be32(11) + SERVER_FIRST),
  redact_msg("R", PgWire.be32(12) + SERVER_FINAL) +
    redact_msg("R", PgWire.be32(0)) +
    redact_msg("K", PgWire.be32(101) + CANCEL_KEY) +
    redact_msg("Z", "I"),
  redact_msg("C", "BEGIN" + NUL) + redact_msg("Z", "T"),
  redact_msg("E", err_body) + redact_msg("Z", "E")
])
c = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
c.connect!
redact_check("scram_idle_clean", redact_obj_clean?(c, SECRETS))
redact_check("scram_idle_shape",
             c.inspect.end_with?(" host=127.0.0.1 port=5432 user=alice dbname=appdb>"))

c.exec("BEGIN")
redact_check("scram_intrans_shape",
             redact_obj_clean?(c, SECRETS) &&
             c.inspect.end_with?(" host=127.0.0.1 port=5432 user=alice dbname=appdb transaction_status=PQTRANS_INTRANS>"))

err_ok = false
begin
  c.exec("INSERT INTO t VALUES (1)")
rescue PG::UniqueViolation => e
  err_ok = redact_err_clean?(e, SECRETS)
end
redact_check("scram_inerror_shape",
             err_ok && redact_obj_clean?(c, SECRETS) &&
             c.inspect.end_with?(" host=127.0.0.1 port=5432 user=alice dbname=appdb transaction_status=PQTRANS_INERROR>"))

c.close
redact_check("closed_clean", redact_obj_clean?(c, SECRETS))
redact_check("closed_shape",
             c.inspect.start_with?("#<PgClientCore:") && c.inspect.end_with?(" finished>") &&
             c.pretty_inspect == c.inspect + "\n")

closed_err_ok = false
begin
  c.exec("SELECT 1")
rescue PG::ConnectionBad => e
  closed_err_ok = redact_err_clean?(e, SECRETS)
end
redact_check("closed_err_clean", closed_err_ok)

# --- Marshal.dump after connect!, close, and failed startup -------------------

# Open and closed SCRAM connection (including pipelined post-startup message).
notice_after_ready = redact_msg("N", "SNOTICE" + NUL + "Mafter-ready" + NUL + NUL)
select_one_reply = redact_msg("C", "SELECT 1" + NUL) + redact_msg("Z", "I")
dt = DrainingTransport.new([
  redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
  redact_msg("R", PgWire.be32(11) + SERVER_FIRST),
  redact_msg("R", PgWire.be32(12) + SERVER_FINAL) +
    redact_msg("R", PgWire.be32(0)) +
    redact_msg("K", PgWire.be32(101) + CANCEL_KEY) +
    redact_msg("Z", "I") +
    notice_after_ready,
  select_one_reply
])
mc = PgClientCore.new(dt, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
mc.connect!
redact_check("marshal_scram_open_clean", redact_clean?(Marshal.dump(mc), SECRETS))
r = mc.exec("SELECT 1")
redact_check("post_compact_exec_ok", r.cmd_tag == "SELECT 1")
mc.close
redact_check("marshal_scram_closed_clean", redact_clean?(Marshal.dump(mc), SECRETS))

# Open and closed cleartext connection.
dt_clear = DrainingTransport.new([
  redact_msg("R", PgWire.be32(3)),
  redact_msg("R", PgWire.be32(0)) + redact_msg("Z", "I")
])
mc_clear = PgClientCore.new(dt_clear, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
mc_clear.connect!
redact_check("marshal_clear_open_clean", redact_clean?(Marshal.dump(mc_clear), SECRETS))
mc_clear.close
redact_check("marshal_clear_closed_clean", redact_clean?(Marshal.dump(mc_clear), SECRETS))

# Failed startup clears @password, @nonce, and buffered auth frames.
fatal_pw = redact_msg("E", "SFATAL" + NUL + "VFATAL" + NUL + "C28P01" + NUL +
                           "Mpassword authentication failed" + NUL + NUL)
dt_fail = DrainingTransport.new([
  redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
  redact_msg("R", PgWire.be32(11) + SERVER_FIRST) +
    redact_msg("K", PgWire.be32(101) + CANCEL_KEY) +
    fatal_pw
])
mc_fail = PgClientCore.new(dt_fail, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
failed_clean = false
begin
  mc_fail.connect!
rescue PG::InvalidPassword
  failed_clean = redact_clean?(Marshal.dump(mc_fail), SECRETS)
end
redact_check("marshal_failed_startup_clean", failed_clean)

# Closing an unconnected client clears credentials too.
mc_unconn = PgClientCore.new(DrainingTransport.new([]), "alice", "appdb", PW_MARKER, NONCE_MARKER)
mc_unconn.close
redact_check("marshal_unconnected_closed_clean", redact_clean?(Marshal.dump(mc_unconn), SECRETS))

# --- Every startup failure path: client inspect/pp/to_s and exception clean ---

failure_cases = [
  ["fail_clear_pw", [redact_msg("R", PgWire.be32(3)), fatal_pw]],
  ["fail_scram_pw", [redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
                     redact_msg("R", PgWire.be32(11) + SERVER_FIRST), fatal_pw]],
  ["fail_scram_malformed_echo", [redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
                                 redact_msg("R", PgWire.be32(11) + "r=" + NONCE_MARKER + "srv,s=" + SALT_B64)]],
  ["fail_scram_bad_nonce", [redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
                            redact_msg("R", PgWire.be32(11) + "r=wrong,s=" + SALT_B64 + ",i=4096")]],
  ["fail_scram_bad_sig", [redact_msg("R", PgWire.be32(10) + "SCRAM-SHA-256" + NUL + NUL),
                          redact_msg("R", PgWire.be32(11) + SERVER_FIRST),
                          redact_msg("R", PgWire.be32(12) + "v=bad")]],
  ["fail_sasl_mech", [redact_msg("R", PgWire.be32(10) + "PLAIN" + NUL + NUL)]],
  ["fail_md5", [redact_msg("R", PgWire.be32(5) + "salt")]],
  ["fail_unknown_auth", [redact_msg("R", PgWire.be32(99))]],
  ["fail_eof", []]
]
i = 0
while i < failure_cases.length
  name = failure_cases[i][0]
  chunks = failure_cases[i][1]
  t = RedactTransport.new(chunks)
  c = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
  ok = false
  begin
    c.connect!
  rescue PG::Error => e
    ok = redact_err_clean?(e, SECRETS) && redact_obj_clean?(c, SECRETS) && c.inspect.end_with?(" finished>")
  end
  redact_check(name, ok)
  i = i + 1
end

t = RedactTransport.new([])
t.fail_writes
c = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
write_fail_ok = false
begin
  c.connect!
rescue PG::ConnectionBad => e
  write_fail_ok = redact_err_clean?(e, SECRETS) && redact_obj_clean?(c, SECRETS) && c.inspect.end_with?(" finished>")
end
redact_check("fail_write", write_fail_ok)

# --- PgScram directly: inspect, pp, and post-exchange secret clearing ---------

sc = PgScram.new("", PW_MARKER, NONCE_MARKER)
redact_check("scram_init_clean", redact_obj_clean?(sc, SECRETS) && sc.inspect == sc.to_s)
sc.client_first
redact_check("scram_first_clean", redact_obj_clean?(sc, SECRETS) && sc.inspect == sc.to_s)
sc.client_final(SERVER_FIRST)
redact_check("scram_final_clean",
             redact_obj_clean?(sc, SECRETS) && sc.inspect == sc.to_s &&
             redact_clean?(Marshal.dump(sc), [PW_MARKER, NONCE_MARKER, PROOF_MARKER]))
verified = sc.verify_server_final(SERVER_FINAL)
redact_check("scram_verified_clean",
             verified &&
             redact_obj_clean?(sc, SECRETS) &&
             redact_clean?(Marshal.dump(sc), SECRETS) &&
             sc.inspect.start_with?("#<PgScram:") && sc.inspect.end_with?(">"))
redact_check("scram_verify_rejects_after_clear",
             !sc.verify_server_final("") && !sc.verify_server_final("garbage") && !sc.verify_server_final(SERVER_FINAL))

sc_user = PgScram.new("alice", PW_MARKER, NONCE_MARKER)
sc_user.client_first
sc_user.client_final(SERVER_FIRST)
redact_check("scram_user_badsig_clears",
             !sc_user.verify_server_final("v=bad") &&
             redact_obj_clean?(sc_user, SECRETS) &&
             redact_clean?(Marshal.dump(sc_user), SECRETS))

sc_fresh = PgScram.new("", PW_MARKER, NONCE_MARKER)
redact_check("scram_verify_rejects_before_final", !sc_fresh.verify_server_final("") && !sc_fresh.verify_server_final("garbage"))

sc_bad = PgScram.new("", PW_MARKER, NONCE_MARKER)
sc_bad.client_final("r=" + NONCE_MARKER + "srv,s=" + SALT_B64)
redact_check("scram_malformed_err_clean",
             sc_bad.error.include?("malformed") &&
             redact_clean?(sc_bad.error, SECRETS) &&
             redact_obj_clean?(sc_bad, SECRETS) &&
             redact_clean?(Marshal.dump(sc_bad), SECRETS))

# --- PgWireParser and PgMsg carrying auth frames and cancel key ---------------

p = PgWireParser.new
p.feed(redact_msg("R", PgWire.be32(11) + SERVER_FIRST) +
       redact_msg("R", PgWire.be32(12) + SERVER_FINAL) +
       redact_msg("K", PgWire.be32(101) + CANCEL_KEY) +
       redact_msg("Z", "I"))
redact_check("parser_buffered_clean",
             redact_obj_clean?(p, SECRETS) &&
             p.inspect.include?(" buffered="))

p.try_next
m11 = p.msg
redact_check("msg_r11_clean",
             redact_obj_clean?(m11, SECRETS) &&
             redact_obj_clean?(p, SECRETS) &&
             m11.inspect.include?(" kind=\"R\"") && m11.inspect.include?(" bytes="))

p.try_next
m12 = p.msg
redact_check("msg_r12_clean",
             redact_obj_clean?(m12, SECRETS) &&
             redact_obj_clean?(p, SECRETS))

p.try_next
mk = p.msg
redact_check("msg_cancel_key_clean",
             redact_obj_clean?(mk, SECRETS) &&
             redact_obj_clean?(p, SECRETS) &&
             mk.inspect.include?(" kind=\"K\""))

# compact! drops consumed R/K frames while preserving the trailing unconsumed Z.
p.compact!
redact_check("parser_compact_marshal_clean",
             redact_clean?(Marshal.dump(p), SECRETS) &&
             p.try_next && p.msg.kind == "Z")

p.feed(redact_msg("K", PgWire.be32(101) + CANCEL_KEY))
p.clear!
redact_check("parser_clear_marshal_clean",
             redact_clean?(Marshal.dump(p), SECRETS) && p.buffered_bytes == 0)

# --- Total inspect/pretty_inspect: .allocate, nil fields, mixed encodings -----

ca = PgClientCore.allocate
redact_check("alloc_client",
             ca.inspect.start_with?("#<PgClientCore:") && ca.inspect.end_with?(" finished>") &&
             ca.pretty_inspect == ca.inspect + "\n")

sca = PgScram.allocate
redact_check("alloc_scram",
             sca.inspect.start_with?("#<PgScram:") && sca.inspect.end_with?(">") &&
             sca.pretty_inspect == sca.inspect + "\n")

pa = PgWireParser.allocate
redact_check("alloc_parser",
             pa.inspect.start_with?("#<PgWireParser:") && pa.inspect.end_with?(" buffered=0>") &&
             pa.pretty_inspect == pa.inspect + "\n")

ma = PgMsg.allocate
redact_check("alloc_msg",
             ma.inspect.start_with?("#<PgMsg:") && ma.inspect.end_with?(" kind=nil bytes=0>") &&
             ma.pretty_inspect == ma.inspect + "\n")

t = RedactTransport.new([])
c_nil = PgClientCore.new(t, nil, nil, PW_MARKER, NONCE_MARKER, nil, nil)
redact_check("nil_fields_client",
             redact_obj_clean?(c_nil, SECRETS) &&
             c_nil.inspect.end_with?(" transaction_status=PQTRANS_UNKNOWN>"))

m_nil_body = PgMsg.new("R", nil)
m_nil_kind = PgMsg.new(nil, "abc")
redact_check("nil_fields_msg",
             m_nil_body.inspect.end_with?(" kind=\"R\" bytes=0>") &&
             m_nil_kind.inspect.end_with?(" kind=nil bytes=3>"))

bin_user = "üser".b.freeze
c_mix1 = PgClientCore.new(t, bin_user, "dß", PW_MARKER, NONCE_MARKER)
redact_check("mixed_bin_utf8_user",
             redact_obj_clean?(c_mix1, SECRETS) &&
             c_mix1.inspect.include?(" user=üser dbname=dß") &&
             bin_user.encoding.to_s == "ASCII-8BIT")

bin_host = "höst".b.freeze
c_mix2 = PgClientCore.new(t, "üser", "dß", PW_MARKER, NONCE_MARKER, bin_host, 5432)
redact_check("mixed_bin_utf8_host",
             redact_obj_clean?(c_mix2, SECRETS) &&
             c_mix2.inspect.include?(" host=höst port=5432 user=üser dbname=dß"))

raw_bin = "\xff\xfe".b.freeze
c_raw = PgClientCore.new(t, raw_bin, "dß", PW_MARKER, NONCE_MARKER)
redact_check("mixed_invalid_bin_utf8",
             redact_obj_clean?(c_raw, SECRETS) &&
             c_raw.inspect.include?(" user=\\xFF\\xFE dbname=dß"))

# The same invalid bytes labeled UTF-8 are escaped too, not returned as they are.
raw_utf8 = "\xff\xfe".b.force_encoding("UTF-8").freeze
c_raw8 = PgClientCore.new(t, raw_utf8, "dß", PW_MARKER, NONCE_MARKER)
redact_check("mixed_invalid_utf8_label",
             redact_obj_clean?(c_raw8, SECRETS) &&
             c_raw8.inspect.include?(" user=\\xFF\\xFE dbname=dß") &&
             c_raw8.inspect.valid_encoding?)

c_frozen = PgClientCore.new(t, "alice", "appdb", PW_MARKER, NONCE_MARKER, "127.0.0.1", 5432)
c_frozen.freeze
redact_check("frozen_client", redact_obj_clean?(c_frozen, SECRETS))
