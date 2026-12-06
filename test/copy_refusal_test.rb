# COPY sub-protocol refusal over a scripted transport, CRuby / Spinel parity.
require "pg/client"

class CopyTransport
  def initialize(chunks)
    @chunks = chunks
    @index = 0
    @written = ""
    @closes = 0
    @fail_write_at = -1
    @writes = 0
  end

  def write(data)
    @writes = @writes + 1
    if @fail_write_at >= 0 && @writes >= @fail_write_at
      return -1
    end
    @written = @written + data.b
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
    @closes = @closes + 1
    0
  end

  def fail_write_on(n)
    @fail_write_at = n
  end

  def written
    @written
  end

  def writes
    @writes
  end

  def reads
    @index
  end

  def closes
    @closes
  end
end

def copy_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def copy_msg(kind, body)
  kind + PgWire.be32(body.bytesize + 4) + body.b
end

def copy_ready(status)
  copy_msg("Z", status)
end

def copy_err_msg(sev, state, message)
  nul = PgWire.zero
  copy_msg("E", "S" + sev + nul + "V" + sev + nul + "C" + state + nul + "M" + message + nul + nul)
end

def copy_err_msg_r(sev, state, message, routine)
  nul = PgWire.zero
  copy_msg("E", "S" + sev + nul + "V" + sev + nul + "C" + state + nul + "M" + message + nul + "R" + routine + nul + nul)
end

def copy_fail_marker_for(seed_src, seq)
  seed = PgSha256.digest(seed_src + ":copyfail-seed")
  raw = PgSha256.digest(seed + ":copyfail:" + seq.to_s)
  "copyfail:" + PgBase64.encode(raw.byteslice(0, 9))
end

def copy_fail_marker(seq)
  copy_fail_marker_for("nonce", seq)
end

def copy_fail_wire(seq)
  PgWire.copy_fail("COPY FROM STDIN is not supported [" + copy_fail_marker(seq) + "]")
end

def copy_fail_ext_reply(seq)
  copy_fail_wire(seq) + PgWire.sync + PgWire.close("P", "") + PgWire.sync
end

def copy_fail_err(seq)
  copy_err_msg_r("ERROR", "57014", "COPY from stdin failed: COPY FROM STDIN is not supported [" + copy_fail_marker(seq) + "]", "CopyGetData")
end

def copy_fail_err_no_r(seq)
  copy_err_msg("ERROR", "57014", "COPY from stdin failed: COPY FROM STDIN is not supported [" + copy_fail_marker(seq) + "]")
end

def copy_fail_localized(seq)
  copy_err_msg_r("ERROR", "57014", "échec de COPY from stdin : COPY FROM STDIN is not supported [" + copy_fail_marker(seq) + "]", "CopyGetData")
end

def copy_fail_localized_no_r(seq)
  copy_err_msg("ERROR", "57014", "échec de COPY from stdin : COPY FROM STDIN is not supported [" + copy_fail_marker(seq) + "]")
end

def copy_select_val(val, status)
  nul = PgWire.zero
  tdesc = PgWire.be16(1) + "v" + nul + PgWire.be32(0) + PgWire.be16(0) +
          PgWire.be32(23) + PgWire.be16(4) + PgWire.be32(-1) + PgWire.be16(0)
  drow = PgWire.be16(1) + PgWire.be32(val.bytesize) + val
  copy_msg("T", tdesc) + copy_msg("D", drow) + copy_msg("C", "SELECT 1" + nul) + copy_ready(status)
end

def copy_select_one(status)
  copy_select_val("1", status)
end

def copy_three_selects(client, expected_status)
  r1 = client.exec("SELECT 101")
  s1 = client.transaction_status
  r2 = client.exec("SELECT 202")
  s2 = client.transaction_status
  r3 = client.exec("SELECT 303")
  s3 = client.transaction_status
  r1.ntuples == 1 && r1.getvalue(0, 0) == "101" && s1 == expected_status &&
    r2.ntuples == 1 && r2.getvalue(0, 0) == "202" && s2 == expected_status &&
    r3.ntuples == 1 && r3.getvalue(0, 0) == "303" && s3 == expected_status
end

def copy_chunked(data, step)
  out = [""]
  out.delete_at(0)
  i = 0
  while i < data.bytesize
    out.push(data.byteslice(i, step))
    i = i + step
  end
  out
end

def copy_sent_since(transport, offset)
  w = transport.written
  w.byteslice(offset, w.bytesize - offset).b
end

def copy_transport(chunks)
  startup = copy_msg("R", PgWire.be32(0)) + copy_ready("I")
  all = [startup]
  i = 0
  while i < chunks.length
    all.push(chunks[i])
    i = i + 1
  end
  CopyTransport.new(all)
end

def copy_client(transport)
  c = PgClientCore.new(transport, "u", "d", "", "nonce")
  c.connect!
  c
end

def copy_expect_unsupported(expected_msg)
  caught = false
  begin
    yield
  rescue RuntimeError
    return false
  rescue PG::FeatureNotSupported => e
    caught = e.class.to_s == "PG::FeatureNotSupported" &&
             e.is_a?(PG::Error) &&
             !e.is_a?(RuntimeError) &&
             e.message == expected_msg &&
             e.error == expected_msg &&
             e.result.error_field(PG::PG_DIAG_SQLSTATE).nil?
  end
  caught
end

def copy_expect_server_error(expected_class, expected_state)
  caught = false
  begin
    yield
  rescue RuntimeError
    return false
  rescue PG::Error => e
    caught = e.class.to_s == expected_class &&
             e.is_a?(PG::ServerError) &&
             !e.is_a?(RuntimeError) &&
             e.result.error_field(PG::PG_DIAG_SQLSTATE) == expected_state
  end
  caught
end

NUL = PgWire.zero
COPY_OUT_MSG = "pg: COPY TO STDOUT is not supported: the statement ran on the server and its output was discarded"
COPY_IN = copy_msg("G", [0, 0, 1, 0, 0].pack("C*"))
COPY_OUT = copy_msg("H", [0, 0, 1, 0, 0].pack("C*"))
COPY_BOTH = copy_msg("W", [0, 0, 0].pack("C*"))
COPY_DONE = copy_msg("c", "")
CLOSE_COMPLETE = copy_msg("3", "")
SPOOF_TRIG_ERR = copy_err_msg_r("ERROR", "57014", "COPY from stdin failed: COPY FROM STDIN is not supported", "exec_stmt_raise")
SPOOF_TRIG_NO_R = copy_err_msg("ERROR", "57014", "COPY from stdin failed: COPY FROM STDIN is not supported")
TRIG_ERR = copy_err_msg_r("ERROR", "P0001", "boom from before statement trigger", "exec_stmt_raise")
FREEZE_ERR = copy_err_msg_r("ERROR", "55000", "cannot perform COPY FREEZE because the table was not created or truncated in the current subtransaction", "CopyFrom")
TIMEOUT_ERR = copy_err_msg_r("ERROR", "57014", "canceling statement due to statement timeout", "ProcessInterrupts")
CANCEL_ERR = copy_err_msg_r("ERROR", "57014", "canceling statement due to user request", "ProcessInterrupts")
CLOSE_ERR = copy_err_msg_r("ERROR", "53100", "could not release portal resources", "PortalDrop")
EXT_HEAD = copy_msg("1", "") + copy_msg("2", "") + copy_msg("n", "")
PREP_HEAD = copy_msg("2", "") + copy_msg("n", "")
NOTICE = copy_msg("N", "SNOTICE" + NUL + "Mprogress" + NUL + NUL)
PARAM = copy_msg("S", "application_name" + NUL + "copy" + NUL)
NOTIFY = copy_msg("A", PgWire.be32(42) + "ch" + NUL + "ping" + NUL)
THREE_IDLE = copy_select_val("101", "I") + copy_select_val("202", "I") + copy_select_val("303", "I")

# --- read_result default extended = false ---

t = copy_transport([copy_select_one("I")])
c = copy_client(t)
c.write(PgWire.query("SELECT 1"))
r = c.read_result
copy_check("read_result_default_arg", r.ntuples == 1 && r.getvalue(0, 0) == "1" &&
                                      c.transaction_status == PG::PQTRANS_IDLE)

# --- CopyInResponse (G): exec sends CopyFail; extended adds Sync + Close("P","") + Sync ---

reply_in = copy_chunked(COPY_IN + copy_fail_err(1) + copy_ready("I"), 3)
reply_in.push(THREE_IDLE)
t = copy_transport(reply_in)
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec("COPY t FROM STDIN") }
want = (PgWire.query("COPY t FROM STDIN") + copy_fail_wire(1)).b
copy_check("copy_in_exec_wire", ok && copy_sent_since(t, from) == want)
copy_check("copy_in_exec_recover", c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

# Consecutive COPY FROM STDIN refusals on one connection emit distinct markers,
# and a stale marker from refusal #1 cannot mask a 57014 error on refusal #2.
t = copy_transport([COPY_IN + copy_fail_err_no_r(1) + copy_ready("I"),
                    COPY_IN + copy_fail_err_no_r(2) + copy_ready("I"),
                    COPY_IN + copy_fail_err_no_r(1) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from1 = t.written.bytesize
ok1 = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec("COPY t FROM STDIN") }
sent1 = copy_sent_since(t, from1)
from2 = t.written.bytesize
ok2 = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec("COPY t FROM STDIN") }
sent2 = copy_sent_since(t, from2)
stale_preserved = copy_expect_server_error("PG::QueryCanceled", "57014") { c.exec("COPY t FROM STDIN") }
copy_check("copy_in_distinct_markers", ok1 && ok2 && sent1 != sent2 && stale_preserved &&
                                       copy_three_selects(c, PG::PQTRANS_IDLE))

no_startup_params = [""]
no_startup_params.delete_at(0)

# Distinct connections still emit distinct markers after connect! clears @nonce,
# and an explicit copy_seed overrides the SCRAM nonce. Neither inspect nor Marshal
# shows the raw seed, the nonce or the password. Marshal does carry @copy_seed, a
# digest that only names this connection's CopyFail markers.
ta = copy_transport([COPY_IN + copy_err_msg("ERROR", "57014", "COPY from stdin failed: [" + copy_fail_marker_for("seed-a", 1) + "]") + copy_ready("I")])
ca = PgClientCore.new(ta, "u", "d", "pw-secret-a", "nonce-secret-a", "127.0.0.1", 5432, no_startup_params, "seed-a")
ca.connect!
from_a = ta.written.bytesize
oka = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { ca.exec("COPY t FROM STDIN") }
sent_a = copy_sent_since(ta, from_a)

tb = copy_transport([COPY_IN + copy_err_msg("ERROR", "57014", "COPY from stdin failed: [" + copy_fail_marker_for("seed-b", 1) + "]") + copy_ready("I")])
cb = PgClientCore.new(tb, "u", "d", "pw-secret-b", "nonce-secret-a", "127.0.0.1", 5432, no_startup_params, "seed-b")
cb.connect!
from_b = tb.written.bytesize
okb = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { cb.exec("COPY t FROM STDIN") }
sent_b = copy_sent_since(tb, from_b)

ca_dump = Marshal.dump(ca)
copy_check("copy_in_distinct_seeds_post_connect",
           oka && okb && sent_a != sent_b &&
           !ca.inspect.include?("seed-a") && !ca.inspect.include?("nonce-secret-a") &&
           !ca_dump.include?("seed-a") && !ca_dump.include?("nonce-secret-a") && !ca_dump.include?("pw-secret-a"))

# Simple exec early trigger failure raises the real server error (P0001) and stays aligned.
t = copy_transport([COPY_IN + TRIG_ERR + copy_ready("I"), THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::ServerError", "P0001") { c.exec("COPY t_trig FROM STDIN") }
copy_check("copy_in_exec_trigger", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

# Extended ordinary path (one Z before CloseComplete sentinel, then final Z).
t = copy_transport([EXT_HEAD + COPY_IN,
                    copy_fail_err(1) + copy_ready("I") + CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec_params("COPY t FROM STDIN", []) }
want = (PgWire.parse("", "COPY t FROM STDIN") + PgWire.bind("", "", []) +
        PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync +
        copy_fail_ext_reply(1)).b
copy_check("copy_in_params_wire", ok && copy_sent_since(t, from) == want)
copy_check("copy_in_params_recover", c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                     copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([PREP_HEAD + COPY_IN,
                    copy_fail_err(1) + copy_ready("I") + CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec_prepared("p_in", []) }
want = (PgWire.bind("", "p_in", []) + PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync +
        copy_fail_ext_reply(1)).b
copy_check("copy_in_prepared_wire", ok && copy_sent_since(t, from) == want)
copy_check("copy_in_prepared_recover", c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                       copy_three_selects(c, PG::PQTRANS_IDLE))

# Extended early-failure paths: failing trigger (P0001), COPY FREEZE (55000), and
# trigger statement_timeout (57014) all surface the real server error and drain
# both Z frames through CloseComplete + final Z without misalignment.
early_params = copy_chunked(EXT_HEAD + COPY_IN + TRIG_ERR + copy_ready("I") + copy_ready("I") +
                            CLOSE_COMPLETE + copy_ready("I"), 3)
early_params.push(THREE_IDLE)
t = copy_transport(early_params)
c = copy_client(t)
ok = copy_expect_server_error("PG::ServerError", "P0001") { c.exec_params("COPY t_trig FROM STDIN", []) }
copy_check("copy_in_params_early_trigger", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                           copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([PREP_HEAD + COPY_IN + TRIG_ERR + copy_ready("I") + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::ServerError", "P0001") { c.exec_prepared("p_trig", []) }
copy_check("copy_in_prepared_early_trigger", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                             copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_IN + FREEZE_ERR + copy_ready("I") + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
  c.exec_params("COPY freeze_t FROM STDIN WITH (FREEZE)", [])
end
copy_check("copy_in_freeze_55000", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_IN + TIMEOUT_ERR + copy_ready("I") + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::QueryCanceled", "57014") { c.exec_params("COPY t_slow FROM STDIN", []) }
copy_check("copy_in_trigger_timeout_57014", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                            copy_three_selects(c, PG::PQTRANS_IDLE))

# Trigger spoofing 57014 + CopyFail text preserves PG::QueryCanceled both when
# R is present (exec_stmt_raise) and when R is omitted (missing per-op marker).
t = copy_transport([EXT_HEAD + COPY_IN + SPOOF_TRIG_ERR + copy_ready("I") + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = false
begin
  c.exec_params("COPY t_spoof FROM STDIN", [])
rescue PG::QueryCanceled => e
  ok = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57014" &&
       e.result.error_field(PG::PG_DIAG_SOURCE_FUNCTION) == "exec_stmt_raise"
end
copy_check("copy_in_spoofed_57014", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                    copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_IN + SPOOF_TRIG_NO_R + copy_ready("I") + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = false
begin
  c.exec_params("COPY t_spoof FROM STDIN", [])
rescue PG::QueryCanceled => e
  ok = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57014" &&
       e.result.error_field(PG::PG_DIAG_SOURCE_FUNCTION).nil?
end
copy_check("copy_in_spoofed_57014_no_r", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                         copy_three_selects(c, PG::PQTRANS_IDLE))

# 57014 carrying the current per-op marker but a non-CopyGetData routine still raises
# PG::QueryCanceled, testing the routine guard independently of the marker check.
spoof_marker_wrong_r = copy_err_msg_r(
  "ERROR", "57014",
  "COPY from stdin failed: COPY FROM STDIN is not supported [" + copy_fail_marker(1) + "]",
  "exec_stmt_raise"
)
t = copy_transport([EXT_HEAD + COPY_IN + spoof_marker_wrong_r + copy_ready("I") + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = false
begin
  c.exec_params("COPY t_spoof FROM STDIN", [])
rescue PG::QueryCanceled => e
  ok = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57014" &&
       e.result.error_field(PG::PG_DIAG_SOURCE_FUNCTION) == "exec_stmt_raise"
end
copy_check("copy_in_spoofed_57014_marker_wrong_r", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                                   copy_three_selects(c, PG::PQTRANS_IDLE))

# Genuine CopyFail reply with R omitted (e.g., proxy) carrying our per-op marker
# raises PG::FeatureNotSupported with unchanged public message.
t = copy_transport([EXT_HEAD + COPY_IN + copy_fail_err_no_r(1) + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec_params("COPY t FROM STDIN", []) }
copy_check("copy_in_genuine_no_r", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

# Localized CopyFail carrying our per-op marker raises PG::FeatureNotSupported
# both with R=CopyGetData and with R omitted.
t = copy_transport([EXT_HEAD + COPY_IN + copy_fail_localized(1) + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec_params("COPY t FROM STDIN", []) }
copy_check("copy_in_localized_msg", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                    copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_IN + copy_fail_localized_no_r(1) + copy_ready("I") +
                    CLOSE_COMPLETE + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec_params("COPY t FROM STDIN", []) }
copy_check("copy_in_localized_no_r", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                     copy_three_selects(c, PG::PQTRANS_IDLE))

# Recovery Close returning ErrorResponse instead of CloseComplete completes the
# sync boundary without hanging: when Close error is the only real server error,
# raise it with diagnostics; when the query already had a real error, keep it primary.
t = copy_transport([EXT_HEAD + COPY_IN + copy_fail_err(1) + copy_ready("I") +
                    CLOSE_ERR + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::InsufficientResources", "53100") { c.exec_params("COPY t FROM STDIN", []) }
copy_check("copy_in_close_errors_ordinary", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                            copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_IN + TRIG_ERR + copy_ready("I") + copy_ready("I") +
                    CLOSE_ERR + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::ServerError", "P0001") { c.exec_params("COPY t_trig FROM STDIN", []) }
copy_check("copy_in_close_errors_trigger", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                           copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([copy_msg("C", "BEGIN" + NUL) + copy_ready("T"),
                    EXT_HEAD + COPY_IN + copy_fail_err(1) + copy_ready("E") + CLOSE_ERR + copy_ready("E"),
                    copy_msg("C", "ROLLBACK" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
c.exec("BEGIN")
ok = copy_expect_server_error("PG::InsufficientResources", "53100") { c.exec_params("COPY t FROM STDIN", []) }
st_after = c.transaction_status
c.exec("ROLLBACK")
copy_check("copy_in_close_errors_tx", ok && st_after == PG::PQTRANS_INERROR &&
                                      c.transaction_status == PG::PQTRANS_IDLE &&
                                      copy_three_selects(c, PG::PQTRANS_IDLE))

# CopyIn inside a transaction aborts the transaction block (Z='E'); ROLLBACK recovers.
t = copy_transport([copy_msg("C", "BEGIN" + NUL) + copy_ready("T"),
                    COPY_IN + copy_fail_err(1) + copy_ready("E"),
                    copy_msg("C", "ROLLBACK" + NUL) + copy_ready("I"),
                    copy_msg("C", "BEGIN" + NUL) + copy_ready("T"),
                    EXT_HEAD + COPY_IN + copy_fail_err(2) + copy_ready("E") + CLOSE_COMPLETE + copy_ready("E"),
                    copy_msg("C", "ROLLBACK" + NUL) + copy_ready("I"),
                    copy_msg("C", "BEGIN" + NUL) + copy_ready("T"),
                    PREP_HEAD + COPY_IN + TRIG_ERR + copy_ready("E") + copy_ready("E") + CLOSE_COMPLETE + copy_ready("E"),
                    copy_msg("C", "ROLLBACK" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
c.exec("BEGIN")
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec("COPY t FROM STDIN") }
copy_check("copy_in_tx_inerror", ok && c.ready? && c.transaction_status == PG::PQTRANS_INERROR)
c.exec("ROLLBACK")
c.exec("BEGIN")
ok = copy_expect_unsupported("pg: COPY FROM STDIN is not supported") { c.exec_params("COPY t FROM STDIN", []) }
copy_check("copy_in_params_tx_inerror", ok && c.ready? && c.transaction_status == PG::PQTRANS_INERROR)
c.exec("ROLLBACK")
c.exec("BEGIN")
ok = copy_expect_server_error("PG::ServerError", "P0001") { c.exec_prepared("p_trig", []) }
copy_check("copy_in_prepared_tx_early_trigger", ok && c.ready? && c.transaction_status == PG::PQTRANS_INERROR)
c.exec("ROLLBACK")
copy_check("copy_in_tx_recover", c.transaction_status == PG::PQTRANS_IDLE &&
                                 copy_three_selects(c, PG::PQTRANS_IDLE))

# --- CopyOutResponse (H): discard CopyData (binary, empty, async) through CopyDone ---

bin_data = copy_msg("d", "PGCOPY\n".b + [255, 13, 10, 0, 0, 0].pack("C*"))
empty_data = copy_msg("d", "")
out_stream = COPY_OUT + NOTICE + bin_data + PARAM + empty_data + NOTIFY +
             copy_msg("d", "two\n") + COPY_DONE + copy_msg("C", "COPY 2" + NUL) + copy_ready("I")
reply_out = copy_chunked(out_stream, 3)
reply_out.push(THREE_IDLE)
t = copy_transport(reply_out)
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported(COPY_OUT_MSG) { c.exec("COPY t TO STDOUT") }
copy_check("copy_out_exec_wire", ok && copy_sent_since(t, from) == PgWire.query("COPY t TO STDOUT").b)
copy_check("copy_out_exec_recover", c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                    copy_three_selects(c, PG::PQTRANS_IDLE))

# Extended query CopyOut sends no extra CopyFail/CopyDone/Sync.
t = copy_transport([EXT_HEAD + COPY_OUT + copy_msg("d", "row\n") + COPY_DONE +
                    copy_msg("C", "COPY 1" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported(COPY_OUT_MSG) { c.exec_params("COPY t TO STDOUT", []) }
want = (PgWire.parse("", "COPY t TO STDOUT") + PgWire.bind("", "", []) +
        PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync).b
copy_check("copy_out_params_wire", ok && copy_sent_since(t, from) == want &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([PREP_HEAD + COPY_OUT + COPY_DONE + copy_msg("C", "COPY 0" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported(COPY_OUT_MSG) { c.exec_prepared("p_out", []) }
want = (PgWire.bind("", "p_out", []) + PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync).b
copy_check("copy_out_prepared_zero", ok && copy_sent_since(t, from) == want &&
                                     copy_three_selects(c, PG::PQTRANS_IDLE))

# CopyOut inside a transaction succeeds on the server (Z='T'); transaction stays active.
t = copy_transport([copy_msg("C", "BEGIN" + NUL) + copy_ready("T"),
                    COPY_OUT + copy_msg("d", "a\n") + COPY_DONE + copy_msg("C", "COPY 1" + NUL) + copy_ready("T"),
                    copy_select_one("T"),
                    copy_msg("C", "COMMIT" + NUL) + copy_ready("I")])
c = copy_client(t)
c.exec("BEGIN")
ok = copy_expect_unsupported(COPY_OUT_MSG) { c.exec("COPY t TO STDOUT") }
copy_check("copy_out_tx_active", ok && c.ready? && c.transaction_status == PG::PQTRANS_INTRANS &&
                                 c.exec("SELECT 1").getvalue(0, 0) == "1")
c.exec("COMMIT")
copy_check("copy_out_tx_commit", c.transaction_status == PG::PQTRANS_IDLE)

# Server errors mid-CopyOut inside an active transaction or after CopyOut raise the real server error.
t = copy_transport([copy_msg("C", "BEGIN" + NUL) + copy_ready("T"),
                    COPY_OUT + copy_msg("d", "1\n") +
                    copy_err_msg("ERROR", "22012", "division by zero") + copy_ready("E"),
                    copy_msg("C", "ROLLBACK" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
c.exec("BEGIN")
ok = copy_expect_server_error("PG::DivisionByZero", "22012") { c.exec("COPY (SELECT 1/x) TO STDOUT") }
copy_check("copy_out_mid_error", ok && c.ready? && c.transaction_status == PG::PQTRANS_INERROR)
c.exec("ROLLBACK")
copy_check("copy_out_mid_recover", c.transaction_status == PG::PQTRANS_IDLE &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_OUT + copy_msg("d", "1\n") +
                    copy_err_msg("ERROR", "22012", "division by zero") + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::DivisionByZero", "22012") { c.exec_params("COPY (SELECT 1/x) TO STDOUT", []) }
copy_check("copy_out_params_mid_error", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                        copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([COPY_OUT + copy_msg("d", "1\n") + COPY_DONE + copy_msg("C", "COPY 1" + NUL) +
                    copy_err_msg("ERROR", "22012", "division by zero") + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::DivisionByZero", "22012") { c.exec("COPY t TO STDOUT; SELECT 1/0") }
copy_check("copy_out_batch_error", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                   copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([COPY_OUT + copy_msg("d", "1\n") + CANCEL_ERR + copy_ready("I"), THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::QueryCanceled", "57014") { c.exec("COPY t TO STDOUT") }
copy_check("copy_out_canceled_57014", ok && c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                      copy_three_selects(c, PG::PQTRANS_IDLE))

# --- CopyBothResponse (W): send CopyDone and discard CopyData through CopyDone ---

both_stream = COPY_BOTH + NOTICE + copy_msg("d", "w" + [0, 1, 2, 255].pack("C*")) +
              COPY_DONE + copy_msg("C", "START_STREAMING" + NUL) +
              copy_msg("C", "START_REPLICATION" + NUL) + copy_ready("I")
reply_both = copy_chunked(both_stream, 3)
reply_both.push(THREE_IDLE)
t = copy_transport(reply_both)
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported("pg: COPY BOTH is not supported") { c.exec("START_REPLICATION 0/0") }
want = (PgWire.query("START_REPLICATION 0/0") + PgWire.copy_done).b
copy_check("copy_both_exec_wire", ok && copy_sent_since(t, from) == want)
copy_check("copy_both_exec_recover", c.ready? && c.transaction_status == PG::PQTRANS_IDLE &&
                                     copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([EXT_HEAD + COPY_BOTH + copy_msg("d", "x") + COPY_DONE +
                    copy_msg("C", "COPY 0" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported("pg: COPY BOTH is not supported") { c.exec_params("COPY_BOTH_CMD", []) }
want = (PgWire.parse("", "COPY_BOTH_CMD") + PgWire.bind("", "", []) +
        PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync + PgWire.copy_done).b
copy_check("copy_both_params_wire", ok && copy_sent_since(t, from) == want &&
                                    copy_three_selects(c, PG::PQTRANS_IDLE))

t = copy_transport([PREP_HEAD + COPY_BOTH + COPY_DONE + copy_msg("C", "COPY 0" + NUL) + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported("pg: COPY BOTH is not supported") { c.exec_prepared("p_both", []) }
want = (PgWire.bind("", "p_both", []) + PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync +
        PgWire.copy_done).b
copy_check("copy_both_prepared_wire", ok && copy_sent_since(t, from) == want &&
                                      copy_three_selects(c, PG::PQTRANS_IDLE))

# CopyBoth followed by a real server ErrorResponse surfaces that server error and stays usable.
t = copy_transport([COPY_BOTH + copy_err_msg("ERROR", "58P01", "requested WAL segment removed") + copy_ready("I"),
                    THREE_IDLE])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_server_error("PG::ServerError", "58P01") { c.exec("START_REPLICATION 0/0") }
want = (PgWire.query("START_REPLICATION 0/0") + PgWire.copy_done).b
copy_check("copy_both_err_recover", ok && copy_sent_since(t, from) == want &&
                                    c.transaction_status == PG::PQTRANS_IDLE &&
                                    copy_three_selects(c, PG::PQTRANS_IDLE))

# --- Multi-statement simple queries containing COPY ---

batch1 = copy_msg("T", PgWire.be16(1) + "v" + NUL + PgWire.be32(0) + PgWire.be16(0) +
                       PgWire.be32(23) + PgWire.be16(4) + PgWire.be32(-1) + PgWire.be16(0)) +
         copy_msg("D", PgWire.be16(1) + PgWire.be32(1) + "1") +
         copy_msg("C", "SELECT 1" + NUL) +
         COPY_OUT + copy_msg("d", "x\n") + COPY_DONE + copy_msg("C", "COPY 1" + NUL) +
         copy_select_one("I")
t = copy_transport([batch1, copy_select_one("I")])
c = copy_client(t)
ok = copy_expect_unsupported(COPY_OUT_MSG) { c.exec("SELECT 1; COPY t TO STDOUT; SELECT 1") }
copy_check("copy_batch_out", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                             c.exec("SELECT 1").getvalue(0, 0) == "1")

# COPY TO STDOUT; COPY FROM STDIN (no other server error): sends CopyFail and raises FeatureNotSupported.
batch2 = COPY_OUT + copy_msg("d", "x\n") + COPY_DONE + copy_msg("C", "COPY 1" + NUL) +
         COPY_IN + copy_fail_err(1) + copy_ready("I")
t = copy_transport([batch2, copy_select_one("I")])
c = copy_client(t)
from = t.written.bytesize
ok = copy_expect_unsupported(COPY_OUT_MSG) { c.exec("COPY t TO STDOUT; COPY t FROM STDIN") }
want = (PgWire.query("COPY t TO STDOUT; COPY t FROM STDIN") + copy_fail_wire(1)).b
copy_check("copy_batch_out_then_in", ok && copy_sent_since(t, from) == want &&
                                     c.transaction_status == PG::PQTRANS_IDLE &&
                                     c.exec("SELECT 1").getvalue(0, 0) == "1")

# COPY TO STDOUT; COPY FREEZE FROM STDIN surfaces FREEZE's real 55000 server error.
batch3 = COPY_OUT + copy_msg("d", "x\n") + COPY_DONE + copy_msg("C", "COPY 1" + NUL) +
         COPY_IN + FREEZE_ERR + copy_ready("I")
t = copy_transport([batch3, THREE_IDLE])
c = copy_client(t)
ok = copy_expect_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
  c.exec("COPY t TO STDOUT; COPY freeze_t FROM STDIN WITH (FREEZE)")
end
copy_check("copy_batch_out_then_freeze", ok && c.transaction_status == PG::PQTRANS_IDLE &&
                                         copy_three_selects(c, PG::PQTRANS_IDLE))

# --- Session loss, FATAL and write failure during COPY refusal ---

t = copy_transport([COPY_OUT + copy_msg("d", "a\n") +
                    copy_err_msg("FATAL", "57P01", "terminating connection")])
c = copy_client(t)
fatal_ok = false
begin
  c.exec("COPY t TO STDOUT")
rescue PG::AdminShutdown => e
  fatal_ok = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
             !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_out_fatal", fatal_ok)

t = copy_transport([COPY_IN + copy_err_msg("FATAL", "57P01", "terminating connection")])
c = copy_client(t)
fatal_in_ok = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::AdminShutdown => e
  fatal_in_ok = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
                !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_fatal", fatal_in_ok)

# FATAL while awaiting the extended-query CloseComplete sentinel still closes at once.
t = copy_transport([EXT_HEAD + COPY_IN + copy_fail_err(1) + copy_ready("I") +
                    copy_err_msg("FATAL", "57P01", "terminating connection")])
c = copy_client(t)
fatal_sentinel_ok = false
begin
  c.exec_params("COPY t FROM STDIN", [])
rescue PG::AdminShutdown => e
  fatal_sentinel_ok = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
                      !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_sentinel_fatal", fatal_sentinel_ok)

t = copy_transport([COPY_OUT + copy_msg("d", "a\n")])
c = copy_client(t)
eof_ok = false
begin
  c.exec("COPY t TO STDOUT")
rescue PG::ConnectionBad => e
  eof_ok = e.message == "pg: connection lost" &&
           !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_out_eof", eof_ok)

t = copy_transport([COPY_IN])
c = copy_client(t)
eof_in_ok = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::ConnectionBad => e
  eof_in_ok = e.message == "pg: connection lost" &&
              !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_eof", eof_in_ok)

# EOF after CloseComplete sentinel but before its ReadyForQuery still closes at once.
t = copy_transport([EXT_HEAD + COPY_IN + copy_fail_err(1) + copy_ready("I") + CLOSE_COMPLETE])
c = copy_client(t)
eof_sentinel_ok = false
begin
  c.exec_params("COPY t FROM STDIN", [])
rescue PG::ConnectionBad => e
  eof_sentinel_ok = e.message == "pg: connection lost" &&
                    !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_sentinel_eof", eof_sentinel_ok)

# Failed refusal writes are distinguishable from EOF: valid completion chunks follow
# COPY_IN / COPY_BOTH, and we assert write 3 was attempted and chunk 3 was never read.
t = copy_transport([COPY_IN, copy_fail_err(1) + copy_ready("I")])
c = copy_client(t)
t.fail_write_on(3)  # write 1 = startup, write 2 = Query, write 3 = CopyFail
wf_in = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::ConnectionBad => e
  wf_in = e.message == "pg: connection lost" &&
          t.writes == 3 && t.reads == 2 &&
          !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_write_fails", wf_in)

t = copy_transport([COPY_BOTH, COPY_DONE + copy_msg("C", "START_REPLICATION" + NUL) + copy_ready("I")])
c = copy_client(t)
t.fail_write_on(3)  # write 1 = startup, write 2 = Query, write 3 = CopyDone
wf_both = false
begin
  c.exec("START_REPLICATION 0/0")
rescue PG::ConnectionBad => e
  wf_both = e.message == "pg: connection lost" &&
            t.writes == 3 && t.reads == 2 &&
            !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_both_write_fails", wf_both)

# When a terminal server error (FATAL/PANIC) arrived in the same read as
# CopyInResponse or CopyBothResponse and the refusal write fails, preserve
# that server diagnostic instead of masking it with PG::ConnectionBad, while
# still marking the connection lost and without reading more bytes.
fatal_shutdown = copy_err_msg("FATAL", "57P01", "terminating connection due to administrator command")

t = copy_transport([COPY_IN + fatal_shutdown])
c = copy_client(t)
t.fail_write_on(3)
wf_in_fatal = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::AdminShutdown => e
  wf_in_fatal = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
                t.writes == 3 && t.reads == 2 &&
                !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
after_closed = false
begin
  c.exec("SELECT 1")
rescue PG::ConnectionBad => e
  after_closed = e.message == "pg: connection is closed" && t.writes == 3
end
copy_check("copy_in_write_fails_buffered_fatal", wf_in_fatal && after_closed)

# A ParameterStatus the recovery scan consumes is kept like one read normally.
late_param = copy_msg("S", "application_name" + NUL + "late" + NUL)
t = copy_transport([COPY_IN + late_param + fatal_shutdown])
c = copy_client(t)
t.fail_write_on(3)
begin
  c.exec("COPY t FROM STDIN")
rescue PG::AdminShutdown
end
sv_closed = false
begin
  c.server_version
rescue PG::ConnectionBad
  sv_closed = true
end
copy_check("copy_write_fails_keeps_param", c.parameter_status("application_name") == "late" && sv_closed)

t = copy_transport([EXT_HEAD + COPY_IN + fatal_shutdown])
c = copy_client(t)
t.fail_write_on(3)
wf_ext_fatal = false
begin
  c.exec_params("COPY t FROM STDIN", [])
rescue PG::AdminShutdown => e
  wf_ext_fatal = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
                 t.writes == 3 && t.reads == 2 &&
                 !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
after_ext_closed = false
begin
  c.exec("SELECT 1")
rescue PG::ConnectionBad => e
  after_ext_closed = e.message == "pg: connection is closed" && t.writes == 3
end
copy_check("copy_in_ext_write_fails_buffered_fatal", wf_ext_fatal && after_ext_closed)

t = copy_transport([COPY_BOTH + copy_msg("d", "x") + fatal_shutdown])
c = copy_client(t)
t.fail_write_on(3)
wf_both_fatal = false
begin
  c.exec("START_REPLICATION 0/0")
rescue PG::AdminShutdown => e
  wf_both_fatal = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
                  t.writes == 3 && t.reads == 2 &&
                  !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
after_both_closed = false
begin
  c.exec("SELECT 1")
rescue PG::ConnectionBad => e
  after_both_closed = e.message == "pg: connection is closed" && t.writes == 3
end
copy_check("copy_both_write_fails_buffered_fatal", wf_both_fatal && after_both_closed)

# Notice followed by PANIC in the same read as CopyInResponse preserves PANIC.
notice_msg = copy_msg("N", "SNOTICE" + NUL + "Mheads up" + NUL + NUL)
panic_msg = copy_err_msg("PANIC", "XX000", "server panic")
t = copy_transport([COPY_IN + notice_msg + panic_msg])
c = copy_client(t)
t.fail_write_on(3)
wf_panic = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::InternalError => e
  wf_panic = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "XX000" &&
             t.writes == 3 && t.reads == 2 &&
             !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_write_fails_buffered_panic", wf_panic)

# Incomplete/truncated FATAL frame in the buffer: do not read more bytes; raise PG::ConnectionBad.
half = fatal_shutdown.bytesize / 2
t = copy_transport([COPY_IN + fatal_shutdown.byteslice(0, half),
                    fatal_shutdown.byteslice(half, fatal_shutdown.bytesize - half)])
c = copy_client(t)
t.fail_write_on(3)
wf_trunc = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::ConnectionBad => e
  wf_trunc = e.message == "pg: connection lost" &&
             t.writes == 3 && t.reads == 2 &&
             !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_write_fails_truncated_fatal", wf_trunc)

# Complete buffered real query error (e.g., statement trigger P0001) alongside
# CopyInResponse is preserved when CopyFail write fails, while marking the
# connection lost and without reading more bytes.
t = copy_transport([COPY_IN + TRIG_ERR + copy_ready("I")])
c = copy_client(t)
t.fail_write_on(3)
wf_query_err = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::ServerError => e
  wf_query_err = e.class.to_s == "PG::ServerError" &&
                 e.result.error_field(PG::PG_DIAG_SQLSTATE) == "P0001" &&
                 t.writes == 3 && t.reads == 2 &&
                 !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
after_query_err_closed = false
begin
  c.exec("SELECT 1")
rescue PG::ConnectionBad => e
  after_query_err_closed = e.message == "pg: connection is closed" && t.writes == 3
end
copy_check("copy_in_write_fails_buffered_query_error", wf_query_err && after_query_err_closed)

# Terminal error (FATAL) wins over an earlier buffered real query error (P0001).
t = copy_transport([COPY_IN + TRIG_ERR + fatal_shutdown])
c = copy_client(t)
t.fail_write_on(3)
wf_fatal_over_query = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::AdminShutdown => e
  wf_fatal_over_query = e.result.error_field(PG::PG_DIAG_SQLSTATE) == "57P01" &&
                        t.writes == 3 && t.reads == 2 &&
                        !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_write_fails_fatal_beats_query_error", wf_fatal_over_query)

# A buffered 57014 reply matching our own CopyFail marker is ignored on write
# failure, keeping PG::ConnectionBad.
t = copy_transport([COPY_IN + copy_fail_err(1) + copy_ready("I")])
c = copy_client(t)
t.fail_write_on(3)
wf_own_copy_fail = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::ConnectionBad => e
  wf_own_copy_fail = e.message == "pg: connection lost" &&
                     t.writes == 3 && t.reads == 2 &&
                     !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_write_fails_ignores_own_copy_fail", wf_own_copy_fail)

# Truncated real query error in the buffer: do not read more bytes; raise PG::ConnectionBad.
half_trig = TRIG_ERR.bytesize / 2
t = copy_transport([COPY_IN + TRIG_ERR.byteslice(0, half_trig),
                    TRIG_ERR.byteslice(half_trig, TRIG_ERR.bytesize - half_trig) + copy_ready("I")])
c = copy_client(t)
t.fail_write_on(3)
wf_trunc_query = false
begin
  c.exec("COPY t FROM STDIN")
rescue PG::ConnectionBad => e
  wf_trunc_query = e.message == "pg: connection lost" &&
                   t.writes == 3 && t.reads == 2 &&
                   !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_in_write_fails_truncated_query_error", wf_trunc_query)

# Complete buffered real query error alongside CopyBothResponse is preserved on CopyDone write failure.
wal_err = copy_err_msg("ERROR", "58P01", "requested WAL segment has already been removed")
t = copy_transport([COPY_BOTH + copy_msg("d", "x") + wal_err + copy_ready("I")])
c = copy_client(t)
t.fail_write_on(3)
wf_both_query = false
begin
  c.exec("START_REPLICATION 0/0")
rescue PG::ServerError => e
  wf_both_query = e.class.to_s == "PG::ServerError" &&
                  e.result.error_field(PG::PG_DIAG_SQLSTATE) == "58P01" &&
                  t.writes == 3 && t.reads == 2 &&
                  !c.ready? && c.transaction_status == PG::PQTRANS_UNKNOWN && t.closes == 1
end
copy_check("copy_both_write_fails_buffered_query_error", wf_both_query)
