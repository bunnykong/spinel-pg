# Streaming multi-row DataRow decode, chunk boundaries, >64 KiB parser
# compaction, UTF-8 / empty / NULL cells, and single-buffer wire encoding.
# Dual-runtime parity: `spin test` diffs compiled output against CRuby.
require "pg/client"

class ChunkTransport
  def initialize(chunks)
    @chunks = chunks
    @index = 0
    @written = "".b
  end

  def write(data)
    @written << data.b
    data.bytesize
  end

  def read_some(max)
    return "" if @index >= @chunks.length
    chunk = @chunks[@index]
    @index = @index + 1
    chunk.b
  end

  def close
    0
  end

  def written
    @written
  end
end

class ReusingChunkTransport
  def initialize(chunks)
    @chunks = chunks
    @index = 0
    @rbuf = "".b
  end

  def write(data)
    data.bytesize
  end

  def read_some(max)
    return "".b if @index >= @chunks.length
    @rbuf.replace(@chunks[@index])
    @index = @index + 1
    @rbuf
  end

  def close
    0
  end
end

def ds_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def ds_msg(kind, body)
  kind.b + PgWire.be32(body.bytesize + 4) + body.b
end

def ds_rowdesc(names, oids)
  body = PgWire.be16(names.length)
  i = 0
  while i < names.length
    body = body + names[i].b + PgWire.zero + PgWire.be32(0) + PgWire.be16(0) +
           PgWire.be32(oids[i]) + PgWire.be16(65535) + PgWire.be32(-1) + PgWire.be16(0)
    i = i + 1
  end
  ds_msg("T", body)
end

def ds_datarow(vals, nullmask)
  body = PgWire.be16(vals.length)
  i = 0
  while i < vals.length
    if nullmask[i] == 1
      body = body + PgWire.be32(-1)
    else
      v = vals[i].b
      body = body + PgWire.be32(v.bytesize) + v
    end
    i = i + 1
  end
  ds_msg("D", body)
end

def ds_client(chunks)
  ready = ds_msg("Z", "I")
  auth = ds_msg("R", PgWire.be32(0)) + ready
  all = [auth]
  i = 0
  while i < chunks.length
    all.push(chunks[i])
    i = i + 1
  end
  t = ChunkTransport.new(all)
  c = PgClientCore.new(t, "u", "d", "", "n")
  c.connect!
  c
end

ready = ds_msg("Z", "I")
parsed = ds_msg("1", "")
bound = ds_msg("2", "")
notice = ds_msg("N", "SNOTICE" + PgWire.zero + "Minterleaved" + PgWire.zero + PgWire.zero)

# --- 1. Multi-row reply split across every kind of chunk boundary -------------
# Includes NULL, empty string "", ASCII, and multi-byte UTF-8 cells, plus an
# interleaved Notice between consecutive DataRows.
rd = ds_rowdesc(["id", "label", "note", "empty"], [23, 25, 25, 25])
r0 = ds_datarow(["1", "café", "", ""], [0, 0, 1, 0])
r1 = ds_datarow(["2", "héllo→wörld", "ok", ""], [0, 0, 0, 0])
r2 = ds_datarow(["3", "", "🚀", ""], [0, 1, 0, 1])
r3 = ds_datarow(["4", "plain", "end", "x"], [0, 0, 0, 0])
reply = parsed + bound + rd + r0 + r1 + notice + r2 + r3 +
        ds_msg("C", "SELECT 4" + PgWire.zero) + ready

# Try chunk sizes that slice inside 'D' headers, inside column lengths, inside
# UTF-8 cell payloads, between 'T' and 'D', and all in one chunk.
sizes = [1, 2, 3, 5, 7, 13, 29, 64, reply.bytesize]
all_splits_ok = true
si = 0
while si < sizes.length
  sz = sizes[si]
  chunks = [""]
  chunks.delete_at(0)
  off = 0
  while off < reply.bytesize
    chunks.push(reply.byteslice(off, sz))
    off = off + sz
  end
  c = ds_client(chunks)
  res = c.exec_params("SELECT 1", [])
  ok = res.ntuples == 4 && res.nfields == 4 &&
       res.fields == ["id", "label", "note", "empty"] &&
       res.ftype(0) == 23 && res.ftype(1) == 25 &&
       res.cmd_tag == "SELECT 4" && res.cmd_tuples == 4 &&
       res.getvalue(0, 0) == "1" && res.getvalue(0, 1) == "café" &&
       res.getvalue(0, 1).encoding.to_s == "UTF-8" &&
       res.getvalue(0, 2).nil? &&
       res.getvalue(0, 3) == "" && !res.getvalue(0, 3).frozen? &&
       res.getvalue(0, 3).encoding.to_s == "UTF-8" &&
       res.getvalue(1, 1) == "héllo→wörld" && res.getvalue(1, 2) == "ok" &&
       res.getvalue(2, 1).nil? && res.getvalue(2, 2) == "🚀" && res.getvalue(2, 3).nil? &&
       res.getvalue(3, 0) == "4" && res.getvalue(3, 3) == "x"
  # Empty cell is unfrozen and distinct across rows/columns
  e0 = res.getvalue(0, 3)
  e0 << "!"
  ok = ok && res.getvalue(1, 3) == ""
  all_splits_ok = all_splits_ok && ok
  si = si + 1
end
ds_check("chunk_splits_exact", all_splits_ok)

# --- 2. Large (>128 KiB) multi-row reply triggers linear compaction -----------
big_rd = ds_rowdesc(["k", "payload"], [23, 25])
big_parts = [big_rd]
pad = "a" * 300
idx = 0
while idx < 450
  big_parts.push(ds_datarow([idx.to_s, pad + idx.to_s], [0, 0]))
  idx = idx + 1
end
big_parts.push(ds_msg("C", "SELECT 450" + PgWire.zero))
big_parts.push(ready)
big_stream = big_parts.join("").b

# Feed in 40 KiB chunks (> 64 KiB total, straddling row boundaries) and all-at-once
big_ok = true
[40960, big_stream.bytesize].each do |csz|
  chunks = [""]
  chunks.delete_at(0)
  off = 0
  while off < big_stream.bytesize
    chunks.push(big_stream.byteslice(off, csz))
    off = off + csz
  end
  c = ds_client(chunks)
  res = c.exec("SELECT k, payload FROM big")
  ok = res.ntuples == 450 && res.nfields == 2 &&
       res.getvalue(0, 0) == "0" && res.getvalue(0, 1) == pad + "0" &&
       res.getvalue(225, 0) == "225" && res.getvalue(225, 1) == pad + "225" &&
       res.getvalue(449, 0) == "449" && res.getvalue(449, 1) == pad + "449"
  big_ok = big_ok && ok
end
ds_check("large_compaction_exact", big_ok)

# --- 3. Parser drains to empty buffer and handles >64 KiB try_next compaction -
p = PgWireParser.new
p.feed(ds_msg("C", "SELECT 1" + PgWire.zero))
p_ok = p.try_next && p.msg.kind == "C" && p.buffered_bytes == 0
# Feeding empty string on empty or partially consumed buffer is a no-op
p.feed("")
p_ok = p_ok && p.buffered_bytes == 0
# >64 KiB single feed drained via try_next exercises the >= 65536 compaction arm
big_tag_body = ("x" * 70000 + PgWire.zero).b
p.feed(ds_msg("C", big_tag_body) + ds_msg("Z", "I"))
p_ok = p_ok && p.try_next && p.msg.kind == "C" && p.msg.body.bytesize == 70001 &&
       p.buffered_bytes == 6 && p.try_next && p.msg.kind == "Z" && p.buffered_bytes == 0
ds_check("parser_drain_and_compact", p_ok)

# --- 4. Multi-statement batch with drained DataRows stays isolated ------------
batch = ds_rowdesc(["a"], [23]) + ds_datarow(["10"], [0]) + ds_datarow(["20"], [0]) +
        ds_msg("C", "SELECT 2" + PgWire.zero) +
        ds_rowdesc(["b"], [25]) + ds_datarow(["final"], [0]) +
        ds_msg("C", "SELECT 1" + PgWire.zero) + ready
c = ds_client([batch])
res = c.exec("SELECT 10 UNION ALL SELECT 20; SELECT 'final'")
ds_check("multi_stmt_drain_isolated",
         res.nfields == 1 && res.fields == ["b"] && res.ftype(0) == 25 &&
         res.ntuples == 1 && res.getvalue(0, 0) == "final" && res.cmd_tag == "SELECT 1")

# --- 5. PgResult#fields returns a fresh copy so nfields always agrees ---------
c = ds_client([parsed + bound + ds_msg("n", "") + ds_msg("C", "INSERT 0 1" + PgWire.zero) + ready,
               bound + ds_msg("n", "") + ds_msg("C", "INSERT 0 1" + PgWire.zero) + ready,
               ds_rowdesc(["id", "name"], [23, 25]) + ds_datarow(["1", "a"], [0, 0]) +
                 ds_msg("C", "SELECT 1" + PgWire.zero) + ready])
r_a = c.exec_params("INSERT INTO t VALUES ($1)", ["1"])
r_b = c.exec_prepared("s1", ["2"])
r_c = c.exec("SELECT id, name FROM t")
fa = r_a.fields
fa.push("mutated")
fc = r_c.fields
fc.push("extra")
ds_check("fields_copy_agrees_with_nfields",
         !fa.frozen? && r_a.fields.length == 0 && r_a.nfields == 0 && r_a.ntuples == 0 && r_a.cmd_tuples == 1 &&
         r_b.fields.length == 0 && r_b.nfields == 0 && r_b.cmd_tuples == 1 &&
         r_c.fields == ["id", "name"] && r_c.fields.length == r_c.nfields && r_c.nfields == 2)

# --- 6. Zero-column DataRow preserves row count -------------------------------
zrow = ds_msg("D", PgWire.be16(0))
c = ds_client([ds_rowdesc([], []) + zrow + zrow + ds_msg("C", "SELECT 2" + PgWire.zero) + ready])
res = c.exec("SELECT FROM generate_series(1, 2)")
ds_check("zero_col_datarow", res.nfields == 0 && res.ntuples == 2 && res.cmd_tag == "SELECT 2")

# --- 7. Non-ASCII UTF-8 parameters & SQL via single-buffer exec_params --------
# Expected wire bytes are hardcoded from the PostgreSQL v3 message format
# (independent of PgWire) so Parse/Bind length regressions fail this test.
utf_sql = "SELECT $1, '" + "é" * 70 + "'"
utf_val = "日本語" * 30
t = ChunkTransport.new([
  ds_msg("R", PgWire.be32(0)) + ready,
  parsed + bound + ds_rowdesc(["v"], [25]) + ds_datarow([utf_val], [0]) +
    ds_msg("C", "SELECT 1" + PgWire.zero) + ready
])
c = PgClientCore.new(t, "u", "d", "", "n")
c.connect!
from = t.written.bytesize
res = c.exec_params(utf_sql, [utf_val, nil, 42])
sent = t.written.byteslice(from, t.written.bytesize - from)
want = ["50000000a100"].pack("H*") + utf_sql.b + ["000000"].pack("H*") +
       ["42000001280000000000030000010e"].pack("H*") + utf_val.b +
       ["ffffffff0000000234320000"].pack("H*") +
       ["44000000065000450000000900000000005300000004"].pack("H*")
ds_check("utf8_single_buf_wire",
         sent == want && res.getvalue(0, 0) == utf_val &&
         utf_sql.encoding.to_s == "UTF-8" && utf_val.encoding.to_s == "UTF-8")

# --- 8. Reusing read-buffer transport (readpartial(max, outbuf) idiom) --------
reuse_rd = ds_rowdesc(["id", "body"], [23, 25])
reuse_pad = "v" * 300
reuse_rows = ds_datarow(["1", reuse_pad + "1"], [0, 0]) +
             ds_datarow(["2", reuse_pad + "2"], [0, 0]) +
             ds_datarow(["3", reuse_pad + "3"], [0, 0])
reuse_reply = reuse_rd + reuse_rows + ds_msg("C", "SELECT 3" + PgWire.zero) + ready
reuse_next = ds_rowdesc(["n"], [25]) + ds_datarow(["next"], [0]) +
             ds_msg("C", "SELECT 1" + PgWire.zero) + ready
reuse_sizes = [4096, 1000, 333, 64, 7, 1]
reuse_ok = true
ri = 0
while ri < reuse_sizes.length
  csz = reuse_sizes[ri]
  rchunks = [ds_msg("R", PgWire.be32(0)) + ready]
  off = 0
  while off < reuse_reply.bytesize
    rchunks.push(reuse_reply.byteslice(off, csz))
    off = off + csz
  end
  rchunks.push(reuse_next)
  rt = ReusingChunkTransport.new(rchunks)
  rc = PgClientCore.new(rt, "u", "d", "", "n")
  rc.connect!
  r_a = rc.exec("SELECT id, body FROM t")
  r_b = rc.exec("SELECT 'next' AS n")
  ok = r_a.ntuples == 3 && r_a.nfields == 2 &&
       r_a.getvalue(0, 0) == "1" && r_a.getvalue(0, 1) == reuse_pad + "1" &&
       r_a.getvalue(1, 0) == "2" && r_a.getvalue(1, 1) == reuse_pad + "2" &&
       r_a.getvalue(2, 0) == "3" && r_a.getvalue(2, 1) == reuse_pad + "3" &&
       r_b.ntuples == 1 && r_b.getvalue(0, 0) == "next"
  reuse_ok = reuse_ok && ok
  ri = ri + 1
end
ds_check("reusing_read_buffer", reuse_ok)

# --- 9. Malformed DataRow frames fail closed with PG::ConnectionBad ----------
m_rd = ds_rowdesc(["a"], [25])
m_good = ds_datarow(["abc"], [0])
m_cmd = ds_msg("C", "SELECT 2" + PgWire.zero)
malformed_cases = [
  m_rd + ds_msg("D", PgWire.be16(1) + PgWire.be32(5) + "x") + m_good + m_cmd + ready,       # column length past frame
  m_rd + ds_msg("D", PgWire.be16(2) + PgWire.be32(1) + "p" + PgWire.be32(1) + "q") + m_good + m_cmd + ready, # too many cols
  m_rd + ds_msg("D", PgWire.be16(0)) + m_cmd + ready,                                        # too few cols
  m_rd + ds_msg("D", PgWire.be16(1) + PgWire.be32(1) + "a" + "Z") + m_cmd + ready,           # trailing bytes
  m_rd + ds_msg("D", PgWire.be16(1) + PgWire.be32(-2)) + m_cmd + ready,                      # negative length != -1
  m_rd + ds_msg("D", PgWire.be16(1) + "\x00\x00".b) + m_cmd + ready,                         # truncated column length
  m_rd + ds_msg("D", "\x00".b) + m_cmd + ready,                                              # truncated ncols header
  m_rd + "D\x00\x00\x00\x03".b + m_cmd + ready,                                              # invalid DataRow length < 4
  m_rd + "D\xff\xff\xff\xff".b + m_cmd + ready,                                              # negative DataRow length
  m_rd + "C\x00\x00\x00\x03".b + ready,                                                      # invalid non-DataRow length < 4
  ds_datarow(["orphan"], [0]) + m_cmd + ready                                                # DataRow without RowDescription
]
malformed_ok = true
mi = 0
while mi < malformed_cases.length
  mstream = malformed_cases[mi]
  # Test both buffered drain path (single chunk) and read_msg 'D' path (5-byte chunks)
  [mstream.bytesize, 5].each do |csz|
    mchunks = [""]
    mchunks.delete_at(0)
    off = 0
    while off < mstream.bytesize
      mchunks.push(mstream.byteslice(off, csz))
      off = off + csz
    end
    mc = ds_client(mchunks)
    raised_bad = false
    begin
      mc.exec("SELECT a FROM t")
    rescue PG::ConnectionBad
      raised_bad = true
    end
    closed_after = false
    begin
      mc.exec("SELECT 1")
    rescue PG::ConnectionBad
      closed_after = true
    end
    ok = raised_bad && !mc.ready? && mc.transaction_status == PG::PQTRANS_UNKNOWN && closed_after
    malformed_ok = malformed_ok && ok
  end
  mi = mi + 1
end
ds_check("malformed_datarow_fail_closed", malformed_ok)
