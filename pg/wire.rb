# PostgreSQL frontend/backend protocol v3, wire layer: frontend message
# encoding as pure functions, backend messages through an incremental
# parser. Byte-oriented throughout (getbyte / byteslice / bytesize /
# pack) — same discipline as spinel-redis's RESP layer, and the same
# try_next/ivar parser shape (value-or-nil APIs poison spinel call
# sites to poly).
#
# Dependency-free: parity tests run this under CRuby.
#
# Text is UTF-8 both ways. Startup sets client_encoding UTF8; text joins
# a message as bytes (.b: CRuby won't concatenate a length prefix
# holding a byte >= 0x80 with non-ASCII UTF-8); and PgDecode tags the
# text it slices out of the ASCII-8BIT socket bytes as UTF-8, since
# equal non-ASCII bytes in different encodings aren't ==.

module PgWire
  ZERO = "\x00".b.freeze
  SYNC_MSG = "S\x00\x00\x00\x04".b.freeze
  TERMINATE_MSG = "X\x00\x00\x00\x04".b.freeze
  PORTAL_TAIL = "D\x00\x00\x00\x06P\x00E\x00\x00\x00\x09\x00\x00\x00\x00\x00S\x00\x00\x00\x04".b.freeze

  # -- big-endian integer helpers ---------------------------------------

  def self.append_be32(buf, n)
    buf << ((n >> 24) & 0xff) << ((n >> 16) & 0xff) << ((n >> 8) & 0xff) << (n & 0xff)
  end

  def self.append_be16(buf, n)
    buf << ((n >> 8) & 0xff) << (n & 0xff)
  end

  def self.append_bytes(buf, s)
    if s.ascii_only?
      buf << s
    else
      buf << s.b
    end
  end

  def self.be32(n)
    append_be32("".b, n)
  end

  def self.be16(n)
    append_be16("".b, n)
  end

  def self.read32(s, i)
    b0 = s.getbyte(i)
    b1 = s.getbyte(i + 1)
    b2 = s.getbyte(i + 2)
    b3 = s.getbyte(i + 3)
    v = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    # int32 is signed on the wire (-1 marks a NULL column length)
    if v >= 2147483648
      v = v - 4294967296
    end
    v
  end

  def self.read16(s, i)
    (s.getbyte(i) << 8) | s.getbyte(i + 1)
  end

  # -- frontend messages -------------------------------------------------

  # StartupMessage: no type byte; length + protocol 3.0 + params.
  # `params` holds further name/value pairs, flattened (options,
  # application_name): the server applies them with no extra round trip.
  def self.startup(user, database, params = [])
    body = be32(196608)
    body = body + "user" + zero + user.b + zero
    body = body + "database" + zero + database.b + zero
    i = 0
    while i + 1 < params.length
      body = body + params[i].b + zero + params[i + 1].b + zero
      i += 2
    end
    body = body + "client_encoding" + zero + "UTF8" + zero
    body = body + zero
    be32(body.bytesize + 4) + body
  end

  # 'p' carries every auth response: cleartext password, SASL initial,
  # SASL continue.
  def self.password_message(payload)
    "p" + be32(payload.bytesize + 4) + payload.b
  end

  def self.cleartext_password(password)
    password_message(password + zero)
  end

  def self.sasl_initial(mechanism, client_first)
    password_message(mechanism + zero + be32(client_first.bytesize) + client_first)
  end

  def self.sasl_response(client_final)
    password_message(client_final)
  end

  # Simple query.
  def self.query(sql)
    buf = "".b
    buf << 81 # 'Q'
    append_be32(buf, sql.bytesize + 5)
    append_bytes(buf, sql)
    buf << 0
  end

  # -- extended query: text parameters, text results ----------------------
  #
  # Names, SQL and values join the message as bytes (.b when non-ASCII):
  # under CRuby a binary length prefix holding a byte >= 0x80 can't be
  # concatenated with non-ASCII UTF-8 text (Encoding::CompatibilityError).

  # Append Parse directly to a mutable binary buffer.
  def self.append_parse(buf, name, sql)
    len = 4 + name.bytesize + 1 + sql.bytesize + 1 + 2
    buf << 80 # 'P'
    append_be32(buf, len)
    append_bytes(buf, name)
    buf << 0
    append_bytes(buf, sql)
    buf << 0 << 0 << 0
  end

  # Parse: `sql` becomes statement `name` ("" is the unnamed one). No
  # parameter type OIDs are sent, which asks the server to infer each $n
  # from the SQL (a cast settles one it can't).
  def self.parse(name, sql)
    append_parse("".b, name, sql)
  end

  # Append Bind directly to a mutable binary buffer, patching the 4-byte
  # message length in place once all parameters are written.
  def self.append_bind(buf, portal, statement, params)
    n = params.length
    if n > 65535
      raise "pg: " + n.to_s + " parameters; the protocol allows 65535"
    end
    len_pos = buf.bytesize + 1
    buf << 66 << 0 << 0 << 0 << 0 # 'B' + placeholder length
    append_bytes(buf, portal)
    buf << 0
    append_bytes(buf, statement)
    buf << 0 << 0 << 0 # 0 parameter format codes (all text)
    append_be16(buf, n)
    i = 0
    while i < n
      v = params[i]
      if v.nil?
        buf << 0xff << 0xff << 0xff << 0xff
      else
        s = v.to_s
        append_be32(buf, s.bytesize)
        append_bytes(buf, s)
      end
      i = i + 1
    end
    buf << 0 << 0 # 0 result format codes (all text)
    len = buf.bytesize - len_pos
    buf.setbyte(len_pos, (len >> 24) & 0xff)
    buf.setbyte(len_pos + 1, (len >> 16) & 0xff)
    buf.setbyte(len_pos + 2, (len >> 8) & 0xff)
    buf.setbyte(len_pos + 3, len & 0xff)
    buf
  end

  # Bind: portal <- statement, every parameter and result column in text
  # format. A nil parameter is SQL NULL (length -1); "" is an empty
  # value. Non-String parameters go as their to_s, as in the pg gem.
  def self.bind(portal, statement, params)
    append_bind("".b, portal, statement, params)
  end

  # Describe / Close: target "S" is a prepared statement, "P" a portal.
  def self.describe(target, name)
    buf = "".b
    buf << 68 # 'D'
    append_be32(buf, 4 + target.bytesize + name.bytesize + 1)
    append_bytes(buf, target)
    append_bytes(buf, name)
    buf << 0
  end

  def self.close(target, name)
    buf = "".b
    buf << 67 # 'C'
    append_be32(buf, 4 + target.bytesize + name.bytesize + 1)
    append_bytes(buf, target)
    append_bytes(buf, name)
    buf << 0
  end

  # Execute: max_rows 0 runs the portal to completion. Anything outside
  # 0..2147483647 raises: a larger value would wrap in the int32 field,
  # and the server reads a negative one as "no limit".
  def self.execute(portal, max_rows)
    if max_rows < 0 || max_rows > 2147483647
      raise "pg: max_rows " + max_rows.to_s + " is outside 0..2147483647"
    end
    buf = "".b
    buf << 69 # 'E'
    append_be32(buf, 4 + portal.bytesize + 1 + 4)
    append_bytes(buf, portal)
    buf << 0
    append_be32(buf, max_rows)
  end

  # Sync ends the cycle: the server answers ReadyForQuery, and after an
  # error it skips everything up to here first.
  def self.sync
    SYNC_MSG
  end

  # CopyFail / CopyDone: abort copy-in or close the client side of copy-both.
  def self.copy_fail(message)
    s = message.to_s.b
    "f" + be32(s.bytesize + 4 + 1) + s + zero
  end

  def self.copy_done
    "c" + be32(4)
  end

  def self.terminate
    TERMINATE_MSG
  end

  def self.zero
    ZERO
  end

  # Format an arbitrary value as a UTF-8 string for inspect output without
  # mutating the caller's string or raising on nil or mixed encodings.
  def self.inspect_text(val)
    if val.nil?
      return ""
    end
    s = val.to_s
    if s.bytesize == 0
      return ""
    end
    # A UTF-8 label alone doesn't make the bytes valid: invalid ones take the escaping path below.
    if s.encoding.to_s == "UTF-8" && s.valid_encoding?
      return s
    end
    copy = s.byteslice(0, s.bytesize).force_encoding("UTF-8")
    if copy.valid_encoding?
      return copy
    end
    hex = "0123456789ABCDEF"
    out = ""
    i = 0
    while i < s.bytesize
      byte = s.getbyte(i)
      if byte >= 0x20 && byte <= 0x7e && byte != 0x5c
        out = out + byte.chr
      else
        out = out + "\\x" + hex[byte >> 4] + hex[byte & 0x0f]
      end
      i = i + 1
    end
    out
  end
end

# One backend message: a type byte and its body. Deliberately flat —
# per-type decoding lives in small pure helpers below rather than a
# class hierarchy.
class PgMsg
  def initialize(kind, body)
    @kind = kind
    @body = body
  end

  # Single-char message type: "R", "S", "K", "Z", "T", "D", "C", "E", "N",
  # "I", the extended-query replies "1" ParseComplete, "2" BindComplete,
  # "3" CloseComplete, "t" ParameterDescription, "n" NoData,
  # "s" PortalSuspended (all bodiless but "t"), and the COPY messages
  # "G" CopyInResponse, "H" CopyOutResponse, "W" CopyBothResponse,
  # "d" CopyData, "c" CopyDone.
  def kind
    @kind
  end

  def body
    @body
  end

  def inspect
    base = PgWire.inspect_text(to_s)
    suffix = ""
    if base.end_with?(">")
      base = base.byteslice(0, base.bytesize - 1)
      suffix = ">"
    end
    len = @body.nil? ? 0 : @body.to_s.bytesize
    kind = @kind.nil? ? "nil" : PgWire.inspect_text(@kind.inspect)
    base + " kind=" + kind + " bytes=" + len.to_s + suffix
  end

  def pretty_print(q)
    q.text(inspect)
  end
end

# Incremental backend-message parser. feed() raw socket bytes;
# try_next() true when a whole message was cut (read it via msg()).
class PgWireParser
  def initialize
    @buf = ""
    @pos = 0
    @msg = PgMsg.new("", "")
    @aliased = false
  end

  def inspect
    base = PgWire.inspect_text(to_s)
    suffix = ""
    if base.end_with?(">")
      base = base.byteslice(0, base.bytesize - 1)
      suffix = ">"
    end
    base + " buffered=" + buffered_bytes.to_s + suffix
  end

  def pretty_print(q)
    q.text(inspect)
  end

  EMPTY_BIN = "".b.freeze

  def feed(data)
    n = @buf.bytesize
    if @pos >= n
      @buf = data
      @pos = 0
      @aliased = data.bytesize > 0
    elsif data.bytesize > 0
      if @pos > 0
        @buf = @buf.byteslice(@pos, n - @pos) + data
        @pos = 0
      else
        @buf = @buf + data
      end
      @aliased = false
    end
    @buf
  end

  # Copy any unread tail out of the last fed buffer before the transport
  # can overwrite a reused read buffer. Zero-copy when drained or already owned.
  def detach!
    return nil unless @aliased
    n = @buf.bytesize
    if @pos >= n
      @buf = ""
    else
      @buf = @buf.byteslice(@pos, n - @pos)
    end
    @pos = 0
    @aliased = false
    nil
  end

  def buffered_bytes
    if @buf.nil?
      return 0
    end
    pos = @pos.nil? ? 0 : @pos
    avail = @buf.bytesize - pos
    avail > 0 ? avail : 0
  end

  def msg
    @msg
  end

  # Drop consumed bytes and the last parsed message so startup auth frames
  # and backend cancel keys do not remain buffered on the connection.
  def compact!
    if @buf.nil? || @pos.nil? || @pos >= @buf.bytesize
      @buf = ""
    elsif @pos > 0 || @aliased
      @buf = @buf.byteslice(@pos, @buf.bytesize - @pos)
    end
    @pos = 0
    @aliased = false
    @msg = PgMsg.new("", "")
    nil
  end

  # Discard all buffered bytes and the last parsed message (on close/loss).
  def clear!
    @buf = ""
    @pos = 0
    @aliased = false
    @msg = PgMsg.new("", "")
    nil
  end

  def kind_for_byte(b)
    if b == 68
      "D"
    elsif b == 84
      "T"
    elsif b == 67
      "C"
    elsif b == 90
      "Z"
    elsif b == 49
      "1"
    elsif b == 50
      "2"
    elsif b == 51
      "3"
    elsif b == 110
      "n"
    elsif b == 69
      "E"
    elsif b == 78
      "N"
    elsif b == 83
      "S"
    elsif b == 82
      "R"
    elsif b == 75
      "K"
    elsif b == 73
      "I"
    elsif b == 116
      "t"
    elsif b == 115
      "s"
    elsif b == 65
      "A"
    else
      @buf.byteslice(@pos, 1)
    end
  end

  def try_next
    n = @buf.bytesize
    avail = n - @pos
    if avail < 5
      return false
    end
    len = PgWire.read32(@buf, @pos + 1)     # includes itself, not the type byte
    if len < 4
      @msg = PgMsg.new("", EMPTY_BIN)
      @buf = ""
      @pos = 0
      @aliased = false
      return true
    end
    total = len + 1
    if avail < total
      return false
    end
    kind = kind_for_byte(@buf.getbyte(@pos))
    body = total == 5 ? EMPTY_BIN : @buf.byteslice(@pos + 5, total - 5)
    @msg = PgMsg.new(kind, body)
    @pos = @pos + total
    if @pos == n
      @buf = ""
      @pos = 0
      @aliased = false
    elsif @pos >= 65536 && @pos >= (n >> 1)
      @buf = @buf.byteslice(@pos, n - @pos)
      @pos = 0
      @aliased = false
    end
    true
  end

  # Decode consecutive complete DataRow ('D') frames currently buffered
  # directly into `values` and `nulls`, avoiding PgMsg and body allocations.
  # Returns the number of rows decoded, or -1 if a buffered DataRow is malformed.
  def drain_data_rows(expected_cols, values, nulls)
    buf = @buf
    n = buf.bytesize
    pos = @pos
    count = 0
    while pos + 5 <= n && buf.getbyte(pos) == 68
      b0 = buf.getbyte(pos + 1)
      b1 = buf.getbyte(pos + 2)
      b2 = buf.getbyte(pos + 3)
      b3 = buf.getbyte(pos + 4)
      if b0 >= 128
        return -1
      end
      len = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
      if len < 6
        return -1
      end
      total = len + 1
      if pos + total > n
        break
      end
      if PgDecode.decode_row_into(buf, pos + 5, pos + total, expected_cols, values, nulls) < 0
        return -1
      end
      pos = pos + total
      count = count + 1
    end
    if count > 0
      @pos = pos
      if @pos == n
        @buf = ""
        @pos = 0
        @aliased = false
      elsif @pos >= 65536 && @pos >= (n >> 1)
        @buf = buf.byteslice(@pos, n - @pos)
        @pos = 0
        @aliased = false
      end
    end
    count
  end
end

# Per-type body decoding: small pure helpers over PgMsg bodies.
module PgDecode
  # 'R' authentication code: 0 ok, 3 cleartext, 5 md5, 10 SASL,
  # 11 SASL-continue, 12 SASL-final.
  def self.auth_code(body)
    PgWire.read32(body, 0)
  end

  # 'R' code 10: NUL-separated mechanism list. Returns as one string
  # joined with "," (flat and typed; callers just look for a substring).
  def self.sasl_mechanisms(body)
    out = ""
    i = 4
    n = body.bytesize
    start = i
    while i < n
      if body.getbyte(i) == 0
        if i > start
          if out.bytesize > 0
            out = out + ","
          end
          out = out + body.byteslice(start, i - start)
        end
        start = i + 1
      end
      i = i + 1
    end
    out
  end

  # 'R' codes 11/12: the SASL payload is the rest of the body.
  def self.sasl_data(body)
    body.byteslice(4, body.bytesize - 4)
  end

  # 'Z' status byte: "I" idle, "T" in transaction, "E" failed.
  def self.ready_status(body)
    body.byteslice(0, 1)
  end

  # Single-pass RowDescription decoder: appends field names and unsigned
  # type OIDs in one scan of `body`.
  def self.decode_fields_into(body, fields, types)
    nfields = PgWire.read16(body, 0)
    i = 2
    k = 0
    while k < nfields
      start = i
      while body.getbyte(i) != 0
        i = i + 1
      end
      fields.push(body.byteslice(start, i - start).force_encoding("UTF-8"))
      i = i + 1            # NUL
      types.push(oid_at(body, i + 6))   # past tableoid(4) attnum(2)
      i = i + 18           # tableoid(4) attnum(2) typoid(4) typlen(2) atttypmod(4) format(2)
      k = k + 1
    end
    nfields
  end

  # 'T' RowDescription: just the field names (Array<String>); the rest
  # of each field is skipped (text protocol, everything arrives as
  # strings) except the type OID, which field_types reads.
  def self.field_names(body)
    names = [""]
    names.delete_at(0)
    nfields = PgWire.read16(body, 0)
    i = 2
    k = 0
    while k < nfields
      start = i
      while body.getbyte(i) != 0
        i = i + 1
      end
      names.push(body.byteslice(start, i - start).force_encoding("UTF-8"))
      i = i + 1            # NUL
      i = i + 18           # tableoid(4) attnum(2) typoid(4) typlen(2) atttypmod(4) format(2)
      k = k + 1
    end
    names
  end

  # 'T' again: each field's type OID, parallel to field_names (a flat
  # IntArray, same split as row_values / row_null_flags).
  def self.field_types(body)
    oids = [0]
    oids.delete_at(0)
    nfields = PgWire.read16(body, 0)
    i = 2
    k = 0
    while k < nfields
      while body.getbyte(i) != 0
        i = i + 1
      end
      i = i + 1            # NUL
      oids.push(oid_at(body, i + 6))   # past tableoid(4) attnum(2)
      i = i + 18
      k = k + 1
    end
    oids
  end

  # 't' ParameterDescription: the type OID the server settled on for
  # each $n of a statement.
  def self.param_types(body)
    oids = [0]
    oids.delete_at(0)
    n = PgWire.read16(body, 0)
    k = 0
    while k < n
      oids.push(oid_at(body, 2 + 4 * k))
      k = k + 1
    end
    oids
  end

  # OIDs are unsigned 32-bit; read32 reads the signed int32.
  def self.oid_at(body, i)
    v = PgWire.read32(body, i)
    if v < 0
      v = v + 4294967296
    end
    v
  end

  # Single-pass DataRow decoder for the body span `off...frame_end` in `buf`:
  # appends column values directly to `values` ("" for NULL) and 0/1 flags
  # to `nulls` without intermediate per-row arrays or a body slice.
  # Returns the column count, or -1 if the frame is truncated, overruns
  # `frame_end`, has trailing bytes, has an invalid negative length, or
  # disagrees with `expected_cols` (when >= 0).
  def self.decode_row_into(buf, off, frame_end, expected_cols, values, nulls)
    if off + 2 > frame_end
      return -1
    end
    ncols = (buf.getbyte(off) << 8) | buf.getbyte(off + 1)
    if expected_cols >= 0 && ncols != expected_cols
      return -1
    end
    i = off + 2
    k = 0
    while k < ncols
      if i + 4 > frame_end
        return -1
      end
      b0 = buf.getbyte(i)
      b1 = buf.getbyte(i + 1)
      b2 = buf.getbyte(i + 2)
      b3 = buf.getbyte(i + 3)
      i = i + 4
      if b0 == 255 && b1 == 255 && b2 == 255 && b3 == 255
        values.push("")
        nulls.push(1)
      elsif b0 >= 128
        return -1
      else
        len = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        if len > frame_end - i
          return -1
        end
        if len == 0
          values.push(+"")
        else
          values.push(buf.byteslice(i, len).force_encoding("UTF-8"))
          i = i + len
        end
        nulls.push(0)
      end
      k = k + 1
    end
    if i != frame_end
      return -1
    end
    ncols
  end

  # 'D' DataRow: column values; a NULL column (length -1) becomes the
  # sentinel handed in (the client layer maps it to nil at its edge).
  def self.row_values(body, null_sentinel)
    vals = [""]
    vals.delete_at(0)
    ncols = PgWire.read16(body, 0)
    i = 2
    k = 0
    while k < ncols
      len = PgWire.read32(body, i)
      i = i + 4
      if len < 0
        vals.push(null_sentinel)
      else
        vals.push(body.byteslice(i, len).force_encoding("UTF-8"))
        i = i + len
      end
      k = k + 1
    end
    vals
  end

  # 'D' again, null bitmap: 1 where the column length was -1. Parallel
  # to row_values so the client can keep values in a flat StrArray and
  # nullness in a flat IntArray (monomorphic storage; nil only at the
  # getvalue edge).
  def self.row_null_flags(body)
    flags = [0]
    flags.delete_at(0)
    ncols = PgWire.read16(body, 0)
    i = 2
    k = 0
    while k < ncols
      len = PgWire.read32(body, i)
      i = i + 4
      if len < 0
        flags.push(1)
      else
        flags.push(0)
        i = i + len
      end
      k = k + 1
    end
    flags
  end

  # 'C' CommandComplete tag ("SELECT 2", "INSERT 0 1", ...).
  def self.command_tag(body)
    i = 0
    n = body.bytesize
    while i < n
      if body.getbyte(i) == 0
        return body.byteslice(0, i).force_encoding("UTF-8")
      end
      i = i + 1
    end
    body
  end

  # 'S' ParameterStatus body: [name, value]. ["", ""] when the name or the
  # value has no terminating NUL.
  def self.parameter_status(body)
    n = body.bytesize
    i = 0
    while i < n && body.getbyte(i) != 0
      i += 1
    end
    if i >= n
      return ["", ""]
    end
    j = i + 1
    while j < n && body.getbyte(j) != 0
      j += 1
    end
    if j >= n
      return ["", ""]
    end
    [body.byteslice(0, i).force_encoding("UTF-8"), body.byteslice(i + 1, j - i - 1).force_encoding("UTF-8")]
  end

  # libpq's number for a server_version report: 90624 for 9.6.24, 100023
  # for 10.23. 0 when no number leads or a number is above 9999.
  def self.server_version_num(s)
    nums = [0]
    nums.delete_at(0)
    n = s.bytesize
    i = 0
    while nums.length < 3
      if nums.length > 0
        if i >= n || s.getbyte(i) != 46 # '.'
          break
        end
        i += 1
      end
      # %d skips white space and takes a sign before the digits.
      while i < n && (s.getbyte(i) == 32 || (s.getbyte(i) >= 9 && s.getbyte(i) <= 13))
        i += 1
      end
      neg = false
      if i < n && (s.getbyte(i) == 43 || s.getbyte(i) == 45)
        neg = s.getbyte(i) == 45
        i += 1
      end
      start = i
      v = 0
      while i < n && s.getbyte(i) >= 48 && s.getbyte(i) <= 57
        v = v * 10 + s.getbyte(i) - 48
        i += 1
        if v > 9999
          return 0
        end
      end
      if i == start
        break
      end
      nums.push(neg ? -v : v)
    end
    if nums.length == 3
      (100 * nums[0] + nums[1]) * 100 + nums[2]
    elsif nums.length == 2
      nums[0] >= 10 ? 10000 * nums[0] + nums[1] : (100 * nums[0] + nums[1]) * 100
    elsif nums.length == 1
      10000 * nums[0]
    else
      0
    end
  end

  # 'E'/'N' fields: code byte + cstring, repeated, NUL-terminated list.
  # Returns the field for `code` ("M" message, "S" severity, "C" sqlstate).
  def self.error_field(body, code)
    i = 0
    n = body.bytesize
    while i < n
      c = body.byteslice(i, 1)
      if c == PgWire.zero
        return ""
      end
      start = i + 1
      j = start
      while j < n
        if body.getbyte(j) == 0
          break
        end
        j = j + 1
      end
      if c == code
        return body.byteslice(start, j - start).force_encoding("UTF-8")
      end
      i = j + 1
    end
    ""
  end
end
