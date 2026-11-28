# PgResult#cmd_tuples and #cmd_status conformance — dual-runtime parity.
# Matches pg 1.6.3 / libpq 18's PQcmdTuples (base-10 strtol) and PQcmdStatus.
require "pg/client"

class CmdTuplesTransport
  def initialize(chunks)
    @chunks = chunks
    @index = 0
  end

  def write(data)
    data.bytesize
  end

  def read_some(max)
    return "" if @index >= @chunks.length
    value = @chunks[@index]
    @index = @index + 1
    value
  end

  def close
    0
  end
end

def ct_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def ct_msg(kind, body)
  kind + PgWire.be32(body.bytesize + 4) + body
end

def ct_complete(tag)
  ct_msg("C", tag + PgWire.zero)
end

def ct_desc(name, oid)
  body = PgWire.be16(1) + name + PgWire.zero + PgWire.be32(0) +
         PgWire.be16(0) + PgWire.be32(oid) + PgWire.be16(4) + PgWire.be32(-1) + PgWire.be16(0)
  ct_msg("T", body)
end

def ct_row(val)
  ct_msg("D", PgWire.be16(1) + PgWire.be32(val.bytesize) + val)
end

def ct_result(tag)
  fields = [""]
  fields.delete_at(0)
  values = [""]
  values.delete_at(0)
  nulls = [0]
  nulls.delete_at(0)
  types = [0]
  types.delete_at(0)
  PgResult.new(fields, values, nulls, tag, types)
end

def ct_client(replies)
  ready = ct_msg("Z", "I")
  transport = CmdTuplesTransport.new([ct_msg("R", PgWire.be32(0)) + ready, replies])
  client = PgClientCore.new(transport, "reader", "fixture", "", "nonce")
  client.connect!
  client
end

# --- Direct PgResult tag parsing: all 8 libpq 18 command prefixes ------------

valid_tags = [
  "INSERT 0 0", "INSERT 0 1", "INSERT 0 42", "INSERT 16384 7",
  "INSERT 4294967295 123", "INSERT abc 9", "INSERT  5", "INSERT 0 007",
  "SELECT 0", "SELECT 1", "SELECT 98765", "SELECT 010",
  "UPDATE 0", "UPDATE 3", "UPDATE 100000",
  "DELETE 0", "DELETE 2",
  "MERGE 0", "MERGE 1", "MERGE 15",
  "FETCH 0", "FETCH 4",
  "MOVE 0", "MOVE 8",
  "COPY 0", "COPY 12",
  "SELECT 2147483647", "SELECT 2147483648", "SELECT 4294967296",
  "SELECT 9223372036854775807",
  "SELECT 9223372036854775808",
  "SELECT 9999999999999999999999999",
  "INSERT 0 9223372036854775807",
  "INSERT 0 9223372036854775808"
]
valid_expected = [
  0, 1, 42, 7,
  123, 9, 5, 7,
  0, 1, 98765, 10,
  0, 3, 100000,
  0, 2,
  0, 1, 15,
  0, 4,
  0, 8,
  0, 12,
  2147483647, 2147483648, 4294967296,
  9223372036854775807,
  9223372036854775807,
  9223372036854775807,
  9223372036854775807,
  9223372036854775807
]

all_valid = true
i = 0
while i < valid_tags.length
  r = ct_result(valid_tags[i])
  ok = r.cmd_status == valid_tags[i] &&
       r.cmd_status == r.cmd_tag &&
       r.cmd_tuples.is_a?(Integer) &&
       r.cmd_tuples == valid_expected[i] &&
       r.cmd_tuples == valid_expected[i] &&
       r.cmd_status == valid_tags[i]
  if !ok
    raise "valid tag mismatch: " + valid_tags[i] + " got " + r.cmd_tuples.to_s
  end
  all_valid = all_valid && ok
  i = i + 1
end
ct_check("valid_tags", all_valid)

# ASCII-8BIT tag bytes still parse cleanly without encoding errors.
r_bin = ct_result("UPDATE 9".b)
ct_check("binary_tag", r_bin.cmd_status == "UPDATE 9" && r_bin.cmd_tuples == 9)

# cmd_status hands out a fresh, unfrozen copy (as the pg gem does): changing
# it leaves the result, and cmd_tuples, as they were, and an empty tag too.
r_mut = ct_result("UPDATE 7")
s_mut = r_mut.cmd_status
s_mut.replace("SELECT 999")
r_empty = ct_result("")
s_empty = r_empty.cmd_status
s_empty << "x"
ct_check("cmd_status_copy",
         r_mut.cmd_status == "UPDATE 7" && r_mut.cmd_tuples == 7 &&
         !r_mut.cmd_status.frozen? && r_empty.cmd_status == "" && s_empty == "x")

# --- Non-counting and malformed tags must return 0 (exact PQcmdTuples) -------

zero_tags = [
  "",
  "BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE",
  "CREATE TABLE", "ALTER TABLE", "DROP TABLE", "TRUNCATE TABLE",
  "DECLARE CURSOR", "CLOSE CURSOR", "DEALLOCATE", "SET", "SHOW",
  "LISTEN", "NOTIFY",
  "CREATE TABLE 5", "SAVEPOINT 1", "FOO 42", "EXECUTE 3", "PREPARE 1",
  "select 5", "Select 5", "insert 0 1", "update 3", "delete 2",
  "merge 1", "move 1", "fetch 1", "copy 1",
  " SELECT 5", "SELECT  5", "SELECT 5 ", "SELECT\t5", "UPDATE2",
  "SELECT 1 2", "UPDATE -1", "UPDATE +1", "UPDATE 1a", "UPDATE a1",
  "SELECT", "SELECT ", "UPDATE", "UPDATE ", "DELETE", "DELETE ",
  "MERGE", "MERGE ", "FETCH", "FETCH ", "MOVE", "MOVE ", "COPY", "COPY ",
  "INSERT", "INSERT ", "INSERT  ", "INSERT 0", "INSERT 0 ",
  "INSERT 0  1", "INSERT 0 1 ", "INSERT 0 1 2", "INSERT 0 -1",
  "INSERT 0 +1", "INSERT 0 abc",
  "SELECT 9223372036854775808x",
  "SELECT ５",
  "SELECT 5" + PgWire.zero,
  "SELECT 5" + PgWire.zero + "foo",
  "INSERT " + PgWire.zero + " 5",
  [255, 254, 253, 252, 251, 250, 249, 248].pack("C*")
]

all_zero = true
i = 0
while i < zero_tags.length
  r = ct_result(zero_tags[i])
  ok = r.cmd_status == zero_tags[i] &&
       r.cmd_status == r.cmd_tag &&
       r.cmd_tuples.is_a?(Integer) &&
       r.cmd_tuples == 0
  if !ok
    raise "zero tag mismatch at index " + i.to_s + ": got " + r.cmd_tuples.to_s
  end
  all_zero = all_zero && ok
  i = i + 1
end
ct_check("zero_and_malformed_tags", all_zero)

# --- Scripted PgClientCore protocol paths: exec, exec_params, exec_prepared --

ready = ct_msg("Z", "I")
parsed = ct_msg("1", "")
bound = ct_msg("2", "")
no_data = ct_msg("n", "")
closed_msg = ct_msg("3", "")
empty_msg = ct_msg("I", "")
desc = ct_desc("id", 23)
row1 = ct_row("1")
row2 = ct_row("2")
notif = ct_msg("A", PgWire.be32(42) + "ch" + PgWire.zero + "hi" + PgWire.zero)

# exec across all command types, empty query, and multi-statement batches
exec_replies =
  ct_complete("INSERT 0 2") + ready +
  ct_complete("UPDATE 3") + ready +
  ct_complete("DELETE 1") + ready +
  ct_complete("MERGE 4") + ready +
  desc + row1 + row2 + ct_complete("SELECT 2") + ready +
  ct_complete("MOVE 5") + ready +
  desc + row1 + ct_complete("FETCH 1") + ready +
  ct_complete("COPY 6") + ready +
  ct_complete("CREATE TABLE") + ready +
  ct_complete("BEGIN") + ready +
  empty_msg + ready +
  ct_complete("INSERT 0 1") + ct_complete("UPDATE 7") + ready +
  desc + row1 + ct_complete("SELECT 1") + ct_complete("COMMIT") + ready +
  desc + row1 + ct_complete("SELECT 1") + empty_msg + ready +
  desc + row1 + ct_complete("SELECT 1") + notif + ready

c = ct_client(exec_replies)
r_ins = c.exec("INSERT ...")
r_upd = c.exec("UPDATE ...")
r_del = c.exec("DELETE ...")
r_mrg = c.exec("MERGE ...")
r_sel = c.exec("SELECT ...")
r_mov = c.exec("MOVE ...")
r_fet = c.exec("FETCH ...")
r_cpy = c.exec("COPY ...")
r_ddl = c.exec("CREATE TABLE ...")
r_beg = c.exec("BEGIN")
r_emp = c.exec("")
r_mul1 = c.exec("INSERT ...; UPDATE ...")
r_mul2 = c.exec("SELECT ...; COMMIT")
r_mul3 = c.exec("SELECT ...; ")
r_not = c.exec("SELECT ...")

ct_check("exec_insert", r_ins.cmd_status == "INSERT 0 2" && r_ins.cmd_tuples == 2)
ct_check("exec_update", r_upd.cmd_status == "UPDATE 3" && r_upd.cmd_tuples == 3)
ct_check("exec_delete", r_del.cmd_status == "DELETE 1" && r_del.cmd_tuples == 1)
ct_check("exec_merge", r_mrg.cmd_status == "MERGE 4" && r_mrg.cmd_tuples == 4)
ct_check("exec_select", r_sel.cmd_status == "SELECT 2" && r_sel.cmd_tuples == 2 && r_sel.ntuples == 2)
ct_check("exec_move", r_mov.cmd_status == "MOVE 5" && r_mov.cmd_tuples == 5)
ct_check("exec_fetch", r_fet.cmd_status == "FETCH 1" && r_fet.cmd_tuples == 1 && r_fet.ntuples == 1)
ct_check("exec_copy", r_cpy.cmd_status == "COPY 6" && r_cpy.cmd_tuples == 6)
ct_check("exec_ddl", r_ddl.cmd_status == "CREATE TABLE" && r_ddl.cmd_tuples == 0)
ct_check("exec_begin", r_beg.cmd_status == "BEGIN" && r_beg.cmd_tuples == 0)
ct_check("exec_empty", r_emp.cmd_status == "" && r_emp.cmd_tuples == 0)
ct_check("exec_multi_dml", r_mul1.cmd_status == "UPDATE 7" && r_mul1.cmd_tuples == 7)
ct_check("exec_multi_commit", r_mul2.cmd_status == "COMMIT" && r_mul2.cmd_tuples == 0)
ct_check("exec_multi_empty", r_mul3.cmd_status == "" && r_mul3.cmd_tuples == 0)
ct_check("exec_notify_keeps", r_not.cmd_status == "SELECT 1" && r_not.cmd_tuples == 1)

# exec_params + prepare + exec_prepared + close_prepared
ext_replies =
  parsed + bound + no_data + ct_complete("MERGE 2") + ready +
  parsed + bound + no_data + empty_msg + ready +
  parsed + ready +
  bound + no_data + ct_complete("COPY 8") + ready +
  bound + no_data + empty_msg + ready +
  closed_msg + ready

c2 = ct_client(ext_replies)
rp_mrg = c2.exec_params("MERGE ...", ["1"])
rp_emp = c2.exec_params("", [])
r_prep = c2.prepare("s1", "COPY ...")
rx_cpy = c2.exec_prepared("s1", [])
rx_emp = c2.exec_prepared("s_emp", [])
r_cls = c2.close_prepared("s1")

ct_check("params_merge", rp_mrg.cmd_status == "MERGE 2" && rp_mrg.cmd_tuples == 2)
ct_check("params_empty", rp_emp.cmd_status == "" && rp_emp.cmd_tuples == 0)
ct_check("prepare_empty", r_prep.cmd_status == "" && r_prep.cmd_tuples == 0)
ct_check("prepared_copy", rx_cpy.cmd_status == "COPY 8" && rx_cpy.cmd_tuples == 8)
ct_check("prepared_empty", rx_emp.cmd_status == "" && rx_emp.cmd_tuples == 0)
ct_check("close_empty", r_cls.cmd_status == "" && r_cls.cmd_tuples == 0)

# Earlier retained PgResults keep their own status and tuple counts.
ct_check("retained_unchanged",
         r_ins.cmd_status == "INSERT 0 2" && r_ins.cmd_tuples == 2 &&
         r_mrg.cmd_status == "MERGE 4" && r_mrg.cmd_tuples == 4 &&
         rp_mrg.cmd_status == "MERGE 2" && rp_mrg.cmd_tuples == 2)
