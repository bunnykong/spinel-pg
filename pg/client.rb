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
  def initialize(fields, values, nulls, tag, types, ntuples = -1)
    @fields = fields
    @values = values
    @nulls = nulls
    @tag = tag
    @types = types
    @nfields = fields.length
    if ntuples >= 0
      @ntuples = ntuples
    else
      @ntuples = @nfields == 0 ? 0 : values.length / @nfields
    end
  end

  # Fresh, unfrozen copy each call (as the pg gem does): mutating the
  # returned array cannot make fields disagree with nfields, ftype, or getvalue.
  def fields
    @fields.dup
  end

  def nfields
    @nfields
  end

  # PostgreSQL type OID for a zero-based column, as in the pg gem.
  # RowDescription carries it even when the result contains no rows.
  def ftype(col)
    if col < 0 || col >= @nfields
      raise ArgumentError, "invalid field number " + col.to_s
    end
    @types[col]
  end

  def ntuples
    @ntuples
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
    if n <= 5
      return 0
    end
    p = -1
    b0 = tag.getbyte(0)
    if b0 == 73 # 'I' -> "INSERT "
      if n > 7 && tag.getbyte(1) == 78 && tag.getbyte(2) == 83 && tag.getbyte(3) == 69 &&
         tag.getbyte(4) == 82 && tag.getbyte(5) == 84 && tag.getbyte(6) == 32
        p = 7
        while p < n && tag.getbyte(p) != 32 && tag.getbyte(p) != 0
          p = p + 1
        end
        if p >= n || tag.getbyte(p) != 32
          return 0
        end
        p = p + 1
      end
    elsif b0 == 83 # 'S' -> "SELECT "
      if n > 7 && tag.getbyte(1) == 69 && tag.getbyte(2) == 76 && tag.getbyte(3) == 69 &&
         tag.getbyte(4) == 67 && tag.getbyte(5) == 84 && tag.getbyte(6) == 32
        p = 7
      end
    elsif b0 == 85 # 'U' -> "UPDATE "
      if n > 7 && tag.getbyte(1) == 80 && tag.getbyte(2) == 68 && tag.getbyte(3) == 65 &&
         tag.getbyte(4) == 84 && tag.getbyte(5) == 69 && tag.getbyte(6) == 32
        p = 7
      end
    elsif b0 == 68 # 'D' -> "DELETE "
      if n > 7 && tag.getbyte(1) == 69 && tag.getbyte(2) == 76 && tag.getbyte(3) == 69 &&
         tag.getbyte(4) == 84 && tag.getbyte(5) == 69 && tag.getbyte(6) == 32
        p = 7
      end
    elsif b0 == 70 # 'F' -> "FETCH "
      if n > 6 && tag.getbyte(1) == 69 && tag.getbyte(2) == 84 && tag.getbyte(3) == 67 &&
         tag.getbyte(4) == 72 && tag.getbyte(5) == 32
        p = 6
      end
    elsif b0 == 77 # 'M' -> "MERGE " or "MOVE "
      b1 = tag.getbyte(1)
      if b1 == 69 && n > 6 && tag.getbyte(2) == 82 && tag.getbyte(3) == 71 &&
         tag.getbyte(4) == 69 && tag.getbyte(5) == 32
        p = 6
      elsif b1 == 79 && tag.getbyte(2) == 86 && tag.getbyte(3) == 69 && tag.getbyte(4) == 32
        p = 5
      end
    elsif b0 == 67 # 'C' -> "COPY "
      if tag.getbyte(1) == 79 && tag.getbyte(2) == 80 && tag.getbyte(3) == 89 && tag.getbyte(4) == 32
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
    if row < 0 || row >= @ntuples
      raise ArgumentError, "invalid tuple number " + row.to_s
    end
    if col < 0 || col >= @nfields
      raise ArgumentError, "invalid field number " + col.to_s
    end
    idx = row * @nfields + col
    if @nulls[idx] == 1
      return nil
    end
    @values[idx]
  end
end

class PgClientCore
  # Names kept for parameter_status, besides server_version.
  MAX_PARAMETER_STATUSES = 128

  # `startup_params`: further StartupMessage pairs, flattened (see
  # PgWire.startup). `copy_seed`: seeds the per-operation CopyFail marker;
  # empty falls back to the SCRAM nonce.
  def initialize(transport, user, database, password, scram_nonce, host = "", port = 0, startup_params = [], copy_seed = "")
    @t = transport
    @user = user
    @database = database
    @password = password
    @nonce = scram_nonce
    @host = host.to_s
    @port = port.to_i
    @startup_params = startup_params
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
    # ParameterStatus name/value pairs, flattened.
    @params = [""]
    @params.delete_at(0)
    # Names in @params other than server_version.
    @nparams = 0
    @sversion = 0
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

  # The latest ParameterStatus value for name, or nil if never reported.
  # name converts with to_str and may not contain a NUL byte.
  def parameter_status(name)
    if name.is_a?(String)
      key = name
    elsif name.respond_to?(:to_str, true)
      key = name.send(:to_str)
      if !key.is_a?(String)
        raise TypeError, "can't convert " + name.class.to_s + " to String (" + name.class.to_s + "#to_str gives " + key.class.to_s + ")"
      end
    else
      raise TypeError, "no implicit conversion of " + (name.nil? ? "nil" : name.class.to_s) + " into String"
    end
    if key.b.include?("\0")
      raise ArgumentError, "string contains null byte"
    end
    i = 0
    while i + 1 < @params.length
      if @params[i] == key
        return @params[i + 1].dup.force_encoding("ASCII-8BIT")
      end
      i += 2
    end
    nil
  end

  # As PQserverVersion: 170012 for 17.12. Raises PG::ConnectionBad when
  # closed or when the version is unknown.
  def server_version
    if @lost
      raise_connection_bad("pg: connection is closed")
    end
    if @sversion == 0
      raise_connection_bad("PQserverVersion() can't get server version")
    end
    @sversion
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
        m = @parser.msg
        if m.kind.empty?
          lost!
          raise_connection_bad("pg: malformed message")
        end
        return m
      end
      @parser.detach!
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
      elsif m.kind == "S"
        save_parameter_status(m.body)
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

  def save_parameter_status(body)
    pair = PgDecode.parameter_status(body)
    name = pair[0]
    if name != ""
      i = 0
      while i + 1 < @params.length && @params[i] != name
        i += 2
      end
      if i + 1 < @params.length
        @params[i + 1] = pair[1]
      elsif name == "server_version" || @nparams < MAX_PARAMETER_STATUSES
        @params.push(name)
        @params.push(pair[1])
        if name != "server_version"
          @nparams += 1
        end
      end
      if name == "server_version"
        @sversion = PgDecode.server_version_num(pair[1])
      end
    end
  end
  private :save_parameter_status

  def track_status(body)
    b = body.bytesize > 0 ? body.getbyte(0) : -1
    if b == 73 # 'I'
      @status = PG::PQTRANS_IDLE
    elsif b == 84 # 'T'
      @status = PG::PQTRANS_INTRANS
    elsif b == 69 # 'E'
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
    sasl_open = false
    authed = false
    scram = PgScram.new("", @password, @nonce)
    begin
      write(PgWire.startup(@user, @database, @startup_params))
      while true
        m = read_msg
        if m.kind == "R"
          code = PgDecode.auth_code(m.body)
          if code == 0
            # authenticated; fall through to parameter/ready messages
            if sasl_open
              raise_connection_bad("pg: server sent AuthenticationOk before SCRAM authentication completed")
            end
            authed = true
          elsif code == 3
            write(PgWire.cleartext_password(@password))
          elsif code == 10
            mechs = PgDecode.sasl_mechanisms(m.body)
            if !mechs.include?("SCRAM-SHA-256")
              raise_connection_bad("pg: server offers no supported SASL mechanism (" + mechs + ")")
            end
            write(PgWire.sasl_initial("SCRAM-SHA-256", scram.client_first))
            sasl_open = true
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
            sasl_open = false
          elsif code == 5
            raise_connection_bad("pg: md5 auth not supported (configure scram-sha-256 or password)")
          else
            raise_connection_bad("pg: unsupported auth request code " + code.to_s)
          end
        elsif m.kind == "E"
          raise_error(m.body)
        elsif m.kind == "S"
          if authed
            save_parameter_status(m.body)
          end
        elsif m.kind == "Z"
          track_status(m.body)
          @ready = true
          break
        end
        # "K" BackendKeyData / "N" notices: ignored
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
    buf = "".b
    PgWire.append_parse(buf, "", sql.to_s)
    PgWire.append_bind(buf, "", "", params)
    buf << PgWire::PORTAL_TAIL
    write(buf)
    r = read_result(true)
    r
  end

  # Named prepared statement: parsed once, then run any number of times
  # with exec_prepared (no Parse). The result has no rows.
  def prepare(name, sql)
    buf = "".b
    PgWire.append_parse(buf, name.to_s, sql.to_s)
    buf << PgWire::SYNC_MSG
    write(buf)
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
    write(PgWire.close("S", name.to_s) + PgWire::SYNC_MSG)
    r = read_result(true)
    r
  end

  # Bind `statement` to the unnamed portal, describe it (for the field
  # names), run it to completion, Sync: the caller sends it all in one
  # write. On an error the server skips to the Sync and answers
  # ReadyForQuery, so read_result's drain-then-raise leaves the
  # connection ready for the next call.
  def portal_messages(statement, params)
    buf = "".b
    PgWire.append_bind(buf, "", statement, params)
    buf << PgWire::PORTAL_TAIL
  end

  EMPTY_STRS = ([""].tap { |a| a.delete_at(0) }).freeze
  EMPTY_INTS = ([0].tap { |a| a.delete_at(0) }).freeze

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
    fields = EMPTY_STRS
    types = EMPTY_INTS
    values = EMPTY_STRS
    nulls = EMPTY_INTS
    expected_cols = -1
    row_count = 0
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
        fields = EMPTY_STRS
        types = EMPTY_INTS
        values = EMPTY_STRS
        nulls = EMPTY_INTS
        expected_cols = -1
        row_count = 0
        tag = ""
        complete = false
      end
      if m.kind == "T"
        fields = [""]
        fields.delete_at(0)
        types = [0]
        types.delete_at(0)
        values = [""]
        values.delete_at(0)
        nulls = [0]
        nulls.delete_at(0)
        PgDecode.decode_fields_into(m.body, fields, types)
        expected_cols = fields.length
        drained = @parser.drain_data_rows(expected_cols, values, nulls)
        if drained < 0
          lost!
          raise_connection_bad("pg: malformed DataRow message")
        end
        row_count = drained
      elsif m.kind == "D"
        if expected_cols < 0 || PgDecode.decode_row_into(m.body, 0, m.body.bytesize, expected_cols, values, nulls) < 0
          lost!
          raise_connection_bad("pg: malformed DataRow message")
        end
        drained = @parser.drain_data_rows(expected_cols, values, nulls)
        if drained < 0
          lost!
          raise_connection_bad("pg: malformed DataRow message")
        end
        row_count = row_count + 1 + drained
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
      elsif m.kind == "S"
        save_parameter_status(m.body)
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
          return PgResult.new(fields, values, nulls, tag, types, row_count)
        end
      end
      # "N" notices / "A" notifications: ignored.
      # So are replies with no result data: "1" ParseComplete, "2" BindComplete,
      # "n" NoData (and "3" CloseComplete when not awaiting a COPY sync sentinel).
    end
  end
end
