# Query client over an injected transport duck (write / read_some /
# close) — same architecture as spinel-redis's RedisClientCore: the
# protocol logic tests dual-runtime against a scripted transport, the
# real sp_net transport stays in the compiled-only lanes.
#
# Simple query, plus the extended protocol for parameters and named
# prepared statements; text results either way. COPY / notifications
# are ledgered in the README.
require "pg/wire"
require "pg/scram"
require "pg/errors"

# transaction_status values, as the pg gem names them (ACTIVE never
# shows: a call returns only once ReadyForQuery has arrived).
module PG
  PQTRANS_IDLE = 0
  PQTRANS_ACTIVE = 1
  PQTRANS_INTRANS = 2
  PQTRANS_INERROR = 3
  PQTRANS_UNKNOWN = 4
end

# One query's result. Storage is flat and monomorphic — values in one
# StrArray with a parallel null-flag IntArray — and nil appears only at
# the getvalue edge (the redis-rb-proven String|nil contract).
class PgResult
  def initialize(fields, values, nulls, tag, types)
    @fields = fields
    @values = values
    @nulls = nulls
    @tag = tag
    @types = types
  end

  def fields
    @fields
  end

  def nfields
    @fields.length
  end

  # PostgreSQL type OID for a zero-based column, as in the pg gem.
  # RowDescription carries it even when the result contains no rows.
  def ftype(col)
    if col < 0 || col >= @fields.length
      raise ArgumentError, "invalid field number " + col.to_s
    end
    @types[col]
  end

  def ntuples
    if @fields.length == 0
      return 0
    end
    @values.length / @fields.length
  end

  def cmd_tag
    @tag
  end

  # The pg gem spells cmd_tag as cmd_status (PQcmdStatus). Like the gem, a
  # fresh, unfrozen String each call: changing it can't change the result
  # (or what cmd_tuples reads).
  def cmd_status
    @tag.dup
  end

  # Affected-row count as an Integer, matching the pg gem (libpq 18's
  # PQcmdTuples parsed with base-10 strtol).
  def cmd_tuples
    tag = @tag
    n = tag.bytesize
    p = -1
    if n > 7
      head7 = tag.byteslice(0, 7)
      if head7 == "INSERT "
        p = 7
        while p < n && tag.getbyte(p) != 32 && tag.getbyte(p) != 0
          p = p + 1
        end
        if p >= n || tag.getbyte(p) != 32
          return 0
        end
        p = p + 1
      elsif head7 == "SELECT " || head7 == "DELETE " || head7 == "UPDATE "
        p = 7
      end
    end
    if p < 0 && n > 6
      head6 = tag.byteslice(0, 6)
      if head6 == "FETCH " || head6 == "MERGE "
        p = 6
      end
    end
    if p < 0 && n > 5
      head5 = tag.byteslice(0, 5)
      if head5 == "MOVE " || head5 == "COPY "
        p = 5
      end
    end
    if p < 0 || p >= n
      return 0
    end
    count = 0
    overflow = false
    i = p
    while i < n
      b = tag.getbyte(i)
      if b < 48 || b > 57
        return 0
      end
      if !overflow
        d = b - 48
        if count > 922337203685477580 || (count == 922337203685477580 && d > 7)
          count = 9223372036854775807
          overflow = true
        else
          count = count * 10 + d
        end
      end
      i = i + 1
    end
    count
  end

  def getvalue(row, col)
    if row < 0 || row >= ntuples
      raise ArgumentError, "invalid tuple number " + row.to_s
    end
    if col < 0 || col >= @fields.length
      raise ArgumentError, "invalid field number " + col.to_s
    end
    idx = row * @fields.length + col
    if @nulls[idx] == 1
      return nil
    end
    @values[idx]
  end
end

class PgClientCore
  def initialize(transport, user, database, password, scram_nonce, host = "", port = 0, copy_seed = "")
    @t = transport
    @user = user
    @database = database
    @password = password
    @nonce = scram_nonce
    @host = host.to_s
    @port = port.to_i
    @parser = PgWireParser.new
    @ready = false
    @status = PG::PQTRANS_UNKNOWN
    @lost = false
    seed_src = copy_seed.to_s
    if seed_src == ""
      seed_src = scram_nonce.to_s
    end
    @copy_seed = PgSha256.digest(seed_src + ":copyfail-seed")
    @copy_seq = 0
  end

  def inspect
    base = PgWire.inspect_text(to_s)
    suffix = ""
    if base.end_with?(">")
      base = base.byteslice(0, base.bytesize - 1)
      suffix = ">"
    end
    if @lost || @parser.nil?
      return base + " finished" + suffix
    end
    out = base
    host = PgWire.inspect_text(@host)
    if host.bytesize > 0
      out = out + " host=" + host
    end
    port = @port.nil? ? 0 : @port.to_i
    if port > 0
      out = out + " port=" + port.to_s
    end
    user = PgWire.inspect_text(@user)
    if user.bytesize > 0
      out = out + " user=" + user
    end
    database = PgWire.inspect_text(@database)
    if database.bytesize > 0
      out = out + " dbname=" + database
    end
    if @status != PG::PQTRANS_IDLE
      if @status == PG::PQTRANS_ACTIVE
        out = out + " transaction_status=PQTRANS_ACTIVE"
      elsif @status == PG::PQTRANS_INTRANS
        out = out + " transaction_status=PQTRANS_INTRANS"
      elsif @status == PG::PQTRANS_INERROR
        out = out + " transaction_status=PQTRANS_INERROR"
      else
        out = out + " transaction_status=PQTRANS_UNKNOWN"
      end
    end
    out + suffix
  end

  def pretty_print(q)
    q.text(inspect)
  end

  def ready?
    @ready
  end

  # From the latest ReadyForQuery: PG::PQTRANS_IDLE, _INTRANS, or
  # _INERROR (a failed transaction block; ROLLBACK, or ROLLBACK TO a
  # savepoint, gets out of it). _UNKNOWN before startup and once the
  # connection is closed or lost.
  def transaction_status
    @status
  end

  def close
    if !@lost
      @t.write(PgWire.terminate)
      lost!
    end
  end

  # -- plumbing ----------------------------------------------------------

  def read_msg
    while true
      if @parser.try_next
        return @parser.msg
      end
      chunk = @t.read_some(65536)
      if chunk.bytesize == 0
        lost!
        raise_connection_bad("pg: connection lost")
      end
      @parser.feed(chunk)
    end
  end

  def write(data)
    if @lost
      raise_connection_bad("pg: connection is closed")
    end
    if @t.write(data) < 0
      lost!
      raise_connection_bad("pg: connection lost")
    end
  end

  # Write a COPY refusal frame (CopyFail or CopyDone). If the write fails after
  # a server error was already read into @parser alongside CopyInResponse or
  # CopyBothResponse, prefer a complete buffered terminal error (FATAL/PANIC),
  # then a complete buffered real query error (ignoring a reply to our own
  # CopyFail), before falling back to PG::ConnectionBad — always marking the
  # connection lost and without reading more bytes.
  def write_copy_refusal(data, marker = "")
    if @lost
      raise_connection_bad("pg: connection is closed")
    end
    if @t.write(data) < 0
      err_body = buffered_copy_write_error(marker)
      lost!
      if err_body != ""
        raise_error(err_body)
      end
      raise_connection_bad("pg: connection lost")
    end
  end

  def buffered_copy_write_error(marker)
    query_err = ""
    while @parser.try_next
      m = @parser.msg
      if m.kind == "E"
        if session_ending?(m.body)
          return m.body
        end
        if query_err == "" && !copy_fail_error?(m.body, marker)
          query_err = m.body
        end
      end
    end
    query_err
  end

  def lost!
    @password = ""
    @nonce = ""
    @copy_seed = ""
    @parser.clear!
    if !@lost
      @lost = true
      @ready = false
      @status = PG::PQTRANS_UNKNOWN
      @t.close
    end
    nil
  end

  def raise_connection_bad(message)
    raise PG::ConnectionBad.new(message, PgErrorResult.new(""))
  end

  def raise_feature_not_supported(message)
    raise PG::FeatureNotSupported.new(message, PgErrorResult.new(""))
  end

  def raise_error(body)
    PG.raise_server_error(body)
  end

  # FATAL and PANIC end the session: the server closes the connection
  # without a ReadyForQuery. "V" is the untranslated severity.
  def session_ending?(body)
    sev = PgDecode.error_field(body, "V")
    if sev == ""
      sev = PgDecode.error_field(body, "S")
    end
    sev == "FATAL" || sev == "PANIC"
  end

  # Per-operation CopyFail marker derived from a connection-local hashed seed
  # (kept separate from the SCRAM nonce cleared after startup) and a monotonic
  # counter so a trigger cannot spoof our CopyFail reply even when a peer omits
  # the optional routine field ('R').
  def next_copy_fail_marker
    @copy_seq = @copy_seq + 1
    raw = PgSha256.digest(@copy_seed + ":copyfail:" + @copy_seq.to_s)
    "copyfail:" + PgBase64.encode(raw.byteslice(0, 9))
  end

  # True when an ErrorResponse is PostgreSQL's reply to our own CopyFail:
  # SQLSTATE 57014 carrying our per-operation marker, and when the server
  # supplies the source routine ('R'), emitted by CopyGetData.
  def copy_fail_error?(body, marker)
    if marker == ""
      return false
    end
    code = PgDecode.error_field(body, "C")
    if code != "57014"
      return false
    end
    msg = PgDecode.error_field(body, "M")
    if !msg.include?(marker)
      return false
    end
    routine = PgDecode.error_field(body, "R")
    routine == "" || routine == "CopyGetData"
  end

  def track_status(body)
    s = PgDecode.ready_status(body)
    if s == "I"
      @status = PG::PQTRANS_IDLE
    elsif s == "T"
      @status = PG::PQTRANS_INTRANS
    elsif s == "E"
      @status = PG::PQTRANS_INERROR
    else
      @status = PG::PQTRANS_UNKNOWN
    end
  end

  # -- startup / auth ------------------------------------------------------

  # Drive startup to ReadyForQuery. Handles trust (immediate ok),
  # cleartext password, and SCRAM-SHA-256. MD5 is deliberately not
  # implemented (ledgered; modern servers default to SCRAM).
  def connect!
    @ready = false
    scram = PgScram.new("", @password, @nonce)
    begin
      write(PgWire.startup(@user, @database))
      while true
        m = read_msg
        if m.kind == "R"
          code = PgDecode.auth_code(m.body)
          if code == 0
            # authenticated; fall through to parameter/ready messages
          elsif code == 3
            write(PgWire.cleartext_password(@password))
          elsif code == 10
            mechs = PgDecode.sasl_mechanisms(m.body)
            if !mechs.include?("SCRAM-SHA-256")
              raise_connection_bad("pg: server offers no supported SASL mechanism (" + mechs + ")")
            end
            write(PgWire.sasl_initial("SCRAM-SHA-256", scram.client_first))
          elsif code == 11
            final = scram.client_final(PgDecode.sasl_data(m.body))
            if final.bytesize == 0
              raise_connection_bad("pg: " + scram.error)
            end
            write(PgWire.sasl_response(final))
          elsif code == 12
            if !scram.verify_server_final(PgDecode.sasl_data(m.body))
              raise_connection_bad("pg: server signature verification failed")
            end
          elsif code == 5
            raise_connection_bad("pg: md5 auth not supported (configure scram-sha-256 or password)")
          else
            raise_connection_bad("pg: unsupported auth request code " + code.to_s)
          end
        elsif m.kind == "E"
          raise_error(m.body)
        elsif m.kind == "Z"
          track_status(m.body)
          @ready = true
          break
        end
        # "S" ParameterStatus / "K" BackendKeyData / "N" notices: ignored
      end
      0
    ensure
      scram.clear!
      @password = ""
      @nonce = ""
      if @ready
        @parser.compact!
      else
        lost!
      end
    end
  end

  # -- queries ---------------------------------------------------------------

  # Simple query, text results. Multi-statement strings work (last
  # result wins — enough for v0.1; ledgered).
  def exec(sql)
    write(PgWire.query(sql))
    r = read_result(false)
    r
  end

  # Extended query through the unnamed statement: the parameters travel
  # apart from the SQL ($1, $2, ...), so nothing is quoted or
  # interpolated. nil is SQL NULL; other values go as their to_s.
  def exec_params(sql, params)
    write(PgWire.parse("", sql.to_s) + portal_messages("", params))
    r = read_result(true)
    r
  end

  # Named prepared statement: parsed once, then run any number of times
  # with exec_prepared (no Parse). The result has no rows.
  def prepare(name, sql)
    write(PgWire.parse(name.to_s, sql.to_s) + PgWire.sync)
    r = read_result(true)
    r
  end

  def exec_prepared(name, params)
    write(portal_messages(name.to_s, params))
    r = read_result(true)
    r
  end

  # Frees a prepared statement on the server (the protocol's Close; same
  # effect as DEALLOCATE).
  def close_prepared(name)
    write(PgWire.close("S", name.to_s) + PgWire.sync)
    r = read_result(true)
    r
  end

  # Bind `statement` to the unnamed portal, describe it (for the field
  # names), run it to completion, Sync: the caller sends it all in one
  # write. On an error the server skips to the Sync and answers
  # ReadyForQuery, so read_result's drain-then-raise leaves the
  # connection ready for the next call.
  def portal_messages(statement, params)
    PgWire.bind("", statement, params) + PgWire.describe("P", "") + PgWire.execute("", 0) + PgWire.sync
  end

  # One result, read through ReadyForQuery. An ErrorResponse raises only
  # once ReadyForQuery is in, so the next call starts on a message
  # boundary; one that ends the session raises at once.
  #
  # COPY sub-protocols are refused without breaking the session:
  # - CopyInResponse ('G'): send CopyFail; on extended queries also send
  #   Sync + Close("P", "") + Sync and drain through the Close reply
  #   (CloseComplete '3' or an ErrorResponse after the first ReadyForQuery)
  #   and its ReadyForQuery. PostgreSQL ignores the pipelined Sync during
  #   copy-in (needing a recovery Sync after CopyFail), yet an early
  #   failure such as COPY FREEZE or a BEFORE INSERT statement trigger
  #   fails before consuming that Sync (emitting two ReadyForQuery frames).
  #   Waiting for the recovery Close reply aligns both paths unambiguously.
  # - CopyOutResponse ('H'): discard CopyData ('d') through CopyDone ('c').
  # - CopyBothResponse ('W'): send CopyDone ('c') — walsender treats
  #   CopyFail as FATAL 08P01 — and discard CopyData through CopyDone.
  # Any real server error (other than PostgreSQL's 57014 reply carrying our
  # per-operation CopyFail marker) is raised with its SQLSTATE class rather
  # than masked; if recovery Close errors and is the only real server error,
  # that error is raised after draining its ReadyForQuery.
  def read_result(extended = false)
    fields = [""]
    fields.delete_at(0)
    types = [0]
    types.delete_at(0)
    values = [""]
    values.delete_at(0)
    nulls = [0]
    nulls.delete_at(0)
    tag = ""
    err_body = ""
    close_err_body = ""
    copy_err = ""
    copy_fail_marker = ""
    # Extended COPY-IN recovery Close tracking:
    # 0 = inactive, 1 = waiting for first Z after G, 2 = waiting for Close reply ('3' or 'E').
    close_state = 0
    failed = false
    complete = false
    while true
      m = read_msg
      # Keep the completed result through asynchronous messages and ReadyForQuery,
      # but start fresh when the next command's reply arrives.
      if complete && m.kind != "Z" && m.kind != "N" && m.kind != "S" && m.kind != "A"
        # Fresh typed arrays avoid shifting every accumulated cell on reset.
        fields = [""]
        fields.delete_at(0)
        types = [0]
        types.delete_at(0)
        values = [""]
        values.delete_at(0)
        nulls = [0]
        nulls.delete_at(0)
        tag = ""
        complete = false
      end
      if m.kind == "T"
        fields = PgDecode.field_names(m.body)
        types = PgDecode.field_types(m.body)
        values = [""]
        values.delete_at(0)
        nulls = [0]
        nulls.delete_at(0)
      elsif m.kind == "D"
        row = PgDecode.row_values(m.body, "")
        # Parallel null flags: row_values hands back "" for NULL with a
        # second pass marking which were genuinely null.
        flags = PgDecode.row_null_flags(m.body)
        i = 0
        while i < row.length
          values.push(row[i])
          nulls.push(flags[i])
          i = i + 1
        end
      elsif m.kind == "C"
        tag = PgDecode.command_tag(m.body)
        complete = true
      elsif m.kind == "I"
        complete = true
      elsif m.kind == "G"
        if copy_err == ""
          copy_err = "pg: COPY FROM STDIN is not supported"
        end
        marker = next_copy_fail_marker
        reply = PgWire.copy_fail("COPY FROM STDIN is not supported [" + marker + "]")
        if extended
          reply = reply + PgWire.sync + PgWire.close("P", "") + PgWire.sync
        end
        write_copy_refusal(reply, marker)
        copy_fail_marker = marker
        if extended
          close_state = 1
        end
      elsif m.kind == "3"
        if close_state == 2
          close_state = 0
        end
      elsif m.kind == "H"
        if copy_err == ""
          copy_err = "pg: COPY TO STDOUT is not supported: the statement ran on the server and its output was discarded"
        end
      elsif m.kind == "W"
        if copy_err == ""
          copy_err = "pg: COPY BOTH is not supported"
        end
        write_copy_refusal(PgWire.copy_done)
      elsif m.kind == "d" || m.kind == "c"
        # CopyData / CopyDone: discard while draining an unsupported COPY.
      elsif m.kind == "E"
        if session_ending?(m.body)
          lost!
          raise_error(m.body)
        end
        if close_state == 2
          # ErrorResponse answering our recovery Close; retain it separately
          # from the CopyFail/query error and finish at ReadyForQuery.
          close_err_body = m.body
          close_state = 0
        else
          err_body = m.body
          failed = true
        end
      elsif m.kind == "Z"
        track_status(m.body)
        if close_state == 1
          close_state = 2
        elsif close_state == 0
          if failed
            if !copy_fail_error?(err_body, copy_fail_marker)
              raise_error(err_body)
            end
          end
          if close_err_body != ""
            raise_error(close_err_body)
          end
          if copy_err != ""
            raise_feature_not_supported(copy_err)
          end
          if failed
            raise_error(err_body)
          end
          return PgResult.new(fields, values, nulls, tag, types)
        end
      end
      # "N" notices / "S" parameter changes / "A" notifications: ignored.
      # So are replies with no result data: "1" ParseComplete, "2" BindComplete,
      # "n" NoData (and "3" CloseComplete when not awaiting a COPY sync sentinel).
    end
  end
end
