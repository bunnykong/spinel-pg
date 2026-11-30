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
  # `startup_params`: further StartupMessage pairs, flattened (see
  # PgWire.startup).
  def initialize(transport, user, database, password, scram_nonce, host = "", port = 0, startup_params = [])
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

  def lost!
    @password = ""
    @nonce = ""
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
    scram = PgScram.new("", @password, @nonce)
    begin
      write(PgWire.startup(@user, @database, @startup_params))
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
    r = read_result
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
    r = read_result
    r
  end

  # Named prepared statement: parsed once, then run any number of times
  # with exec_prepared (no Parse). The result has no rows.
  def prepare(name, sql)
    buf = "".b
    PgWire.append_parse(buf, name.to_s, sql.to_s)
    buf << PgWire::SYNC_MSG
    write(buf)
    r = read_result
    r
  end

  def exec_prepared(name, params)
    write(portal_messages(name.to_s, params))
    r = read_result
    r
  end

  # Frees a prepared statement on the server (the protocol's Close; same
  # effect as DEALLOCATE).
  def close_prepared(name)
    write(PgWire.close("S", name.to_s) + PgWire::SYNC_MSG)
    r = read_result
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
  def read_result
    fields = EMPTY_STRS
    types = EMPTY_INTS
    values = EMPTY_STRS
    nulls = EMPTY_INTS
    expected_cols = -1
    row_count = 0
    tag = ""
    err_body = ""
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
      elsif m.kind == "E"
        err_body = m.body
        failed = true
        if session_ending?(m.body)
          lost!
          raise_error(m.body)
        end
      elsif m.kind == "Z"
        track_status(m.body)
        if failed
          raise_error(err_body)
        end
        return PgResult.new(fields, values, nulls, tag, types, row_count)
      end
      # "N" notices / "S" parameter changes / "A" notifications: ignored.
      # So are replies with no result data: "1" ParseComplete, "2" BindComplete, "3"
      # CloseComplete, "n" NoData.
    end
  end
end
