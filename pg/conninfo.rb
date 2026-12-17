# Connection settings as libpq reads them: a conninfo string
# ("host=db port=5432 dbname=app") or a postgres:// URI, parsed as
# PQconninfoParse parses it, then resolved for a connection as libpq
# resolves it: a setting given explicitly, else its PG* environment
# variable, else libpq's default.
#
# Pure Ruby with no FFI, so the tests run it on CRuby and on Spinel.
# Error messages name the setting, never a value that may be secret.
require "pg/errors"

module PG
  # A string's settings as libpq's PQconninfoParse reads them: nothing
  # from the environment, no defaults.
  def self.parse_conninfo(str)
    PgConnInfo.parse(str)
  end
end

class PgConnInfo
  # libpq 18's keywords in its order, each followed by the environment
  # variable libpq falls back to ("-" when there is none).
  KEYWORDS = ("service PGSERVICE user PGUSER password PGPASSWORD passfile PGPASSFILE " +
    "channel_binding PGCHANNELBINDING connect_timeout PGCONNECT_TIMEOUT dbname PGDATABASE " +
    "host PGHOST hostaddr PGHOSTADDR port PGPORT client_encoding PGCLIENTENCODING " +
    "options PGOPTIONS application_name PGAPPNAME fallback_application_name - " +
    "keepalives - keepalives_idle - keepalives_interval - keepalives_count - " +
    "tcp_user_timeout - sslmode PGSSLMODE sslnegotiation PGSSLNEGOTIATION " +
    "sslcompression PGSSLCOMPRESSION sslcert PGSSLCERT sslkey PGSSLKEY " +
    "sslcertmode PGSSLCERTMODE sslpassword - sslrootcert PGSSLROOTCERT sslcrl PGSSLCRL " +
    "sslcrldir PGSSLCRLDIR sslsni PGSSLSNI requirepeer PGREQUIREPEER " +
    "require_auth PGREQUIREAUTH min_protocol_version PGMINPROTOCOLVERSION " +
    "max_protocol_version PGMAXPROTOCOLVERSION ssl_min_protocol_version PGSSLMINPROTOCOLVERSION " +
    "ssl_max_protocol_version PGSSLMAXPROTOCOLVERSION gssencmode PGGSSENCMODE " +
    "krbsrvname PGKRBSRVNAME gsslib PGGSSLIB gssdelegation PGGSSDELEGATION replication - " +
    "target_session_attrs PGTARGETSESSIONATTRS load_balance_hosts PGLOADBALANCEHOSTS " +
    "scram_client_key - scram_server_key - oauth_issuer - oauth_client_id - " +
    "oauth_client_secret - oauth_scope - sslkeylogfile -").split(" ")

  # Shown as [redacted] by inspect.
  SECRETS = ["password", "sslpassword", "scram_client_key", "scram_server_key", "oauth_client_secret"]

  # The client_encoding values this client speaks, compared without case.
  UTF8_NAMES = "utf8,utf-8,utf_8,unicode"

  # Settings this client can't honor yet, with the values it can (none:
  # the setting must be unset). libpq's default is always among them;
  # replication and client_encoding compare without case.
  SSLMODE_LIMIT = "sslmode=disable,allow,prefer"
  LIMITS = (SSLMODE_LIMIT + " sslnegotiation=postgres sslcertmode=disable,allow " +
    "gssencmode=disable,prefer channel_binding=disable,prefer target_session_attrs=any " +
    "min_protocol_version=3.0 max_protocol_version=3.0,3.2,latest load_balance_hosts=disable,random " +
    "replication=false,f,off,no,n,0 client_encoding=" + UTF8_NAMES + " " +
    "service= passfile= require_auth= requirepeer=").split(" ")

  # The server's switches that take an argument, from PostgreSQL 18's
  # "B:bC:c:D:d:EeFf:h:ijk:lN:nOPp:r:S:sTt:v:W:-:".
  ARG_SWITCHES = "BCcDdfhkNprStvW-".bytes

  # libpq 18 refuses these given as "", explicitly or in the environment,
  # rather than falling back to the default.
  NOT_EMPTY = ["sslmode", "sslnegotiation", "sslcertmode", "gssencmode", "channel_binding",
    "target_session_attrs", "min_protocol_version", "max_protocol_version", "load_balance_hosts", "service"]

  # Positional settings: the pg gem's order, and this client's own for five.
  GEM_ORDER = ["host", "port", "options", "tty", "dbname", "user", "password"]
  FIVE_ORDER = ["host", "port", "dbname", "user", "password"]

  def self.parse(str)
    info = PgConnInfo.new
    if str.start_with?("postgresql://")
      info.parse_uri(str, 13)
    elsif str.start_with?("postgres://")
      info.parse_uri(str, 11)
    else
      info.parse_pairs(str)
    end
    info
  end

  # PG.connect's arguments, as the pg gem's parse_connect_args reads
  # them: a trailing Hash of settings comes off first. What remains is one
  # string, which names the host when it has no "=" or "://" (nil and ""
  # name the empty host), or positional settings. The Hash overrides
  # those, and keywords override them all.
  def self.from_args(args, settings)
    info = PgConnInfo.new
    trailing = args.length > 0 && args[args.length - 1].is_a?(Hash)
    given = trailing ? args[0, args.length - 1] : args
    if given.length == 1
      s = given[0].to_s
      if s.include?("=") || s.include?("://")
        info = PgConnInfo.parse(s)
      else
        info.set("host", s)
      end
    elsif given.length > 7
      raise ArgumentError, "PG.connect: at most 7 positional arguments"
    else
      order = given.length == 5 ? FIVE_ORDER : GEM_ORDER
      given.each_with_index { |v, i| info.set(order[i], v.to_s) if !v.nil? && order[i] != "tty" }
    end
    # A trailing Hash plus separate keywords is our own form. Keep
    # applying the two in argument order.
    if trailing && !settings.empty?
      return info.set_all(args[args.length - 1]).set_all(settings)
    end
    # Spinel can turn an indifferent Hash into a plain Hash at **h.
    # Its String keys survive. Keep argument order for any such
    # keywords, even when the caller supplied a plain Hash.
    if settings.keys.any? { |key| key.is_a?(String) }
      return info.set_all(settings)
    end
    # The gem merges into the parsed Symbol keys before libpq sees
    # the names as strings. Updating :sslmode keeps its position,
    # while an indifferent Hash's "sslmode" appends a separate entry.
    options = trailing ? args[args.length - 1] : settings
    parsed = {}
    info.keys.each { |key| parsed[key.to_sym] = info[key] }
    info.set_all(parsed.merge(options.transform_keys(&:to_sym)))
  end

  def initialize
    @vals = Array.new(KEYWORDS.length / 2, "")
    @given = Array.new(KEYWORDS.length / 2, 0)
  end

  def slot(key)
    i = 0
    while i < KEYWORDS.length
      return i / 2 if KEYWORDS[i] == key
      i += 2
    end
    -1
  end

  # Store one setting, as libpq's conninfo_storeval does: requiressl is
  # sslmode, "require" when its value starts with "1", else "prefer".
  def set(key, value)
    i = slot(key == "requiressl" ? "sslmode" : key)
    raise_bad("invalid connection option \"" + key + "\"") if i < 0
    # The value as given, before requiressl replaces it. A byte scan:
    # String#include? stopped at NUL before matz/spinel#1778.
    value.each_byte { |b| raise_bad("a NUL byte in " + key) if b == 0 }
    value = value.start_with?("1") ? "require" : "prefer" if key == "requiressl"
    @vals[i] = value
    @given[i] = 1
    self
  end

  # Keys may be Symbols; nil is "", as the gem quotes it.
  def set_all(settings)
    settings.each { |k, v| set(k.to_s, v.nil? ? "" : v.to_s) }
    self
  end

  # The value given for `key`, or nil.
  def [](key)
    i = slot(key)
    return nil if i < 0 || @given[i] == 0
    @vals[i]
  end

  # Keywords given, in libpq's order. Copies, as the pg gem returns: a
  # caller changing one must not change the table.
  def keys
    out = [""]
    out.delete_at(0)
    i = 0
    while i < @given.length
      out.push(KEYWORDS[i * 2].dup) if @given[i] == 1
      i += 1
    end
    out
  end

  def inspect
    s = "#<PgConnInfo"
    i = 0
    while i < @given.length
      if @given[i] == 1
        k = KEYWORDS[i * 2]
        s = s + " " + k + "=" + (SECRETS.include?(k) ? "[redacted]" : @vals[i].inspect)
      end
      i += 1
    end
    s + ">"
  end

  def pretty_print(q)
    q.text(inspect)
  end

  # -- resolved for a connection --------------------------------------------

  # As in libpq, even an empty PGSSLMODE takes precedence over PGREQUIRESSL.
  def requiressl_fallback?(env)
    env == "PGSSLMODE" && !ENV.key?(env) && ENV.fetch("PGREQUIRESSL", "").start_with?("1")
  end
  private :requiressl_fallback?

  # Given, or in the environment, even as "".
  def present?(key)
    i = slot(key)
    env = KEYWORDS[i * 2 + 1]
    @given[i] == 1 || (env != "-" && ENV.key?(env)) || requiressl_fallback?(env)
  end

  # Given, else the environment, else "" (libpq's default applies).
  def setting(key)
    i = slot(key)
    return @vals[i] if @given[i] == 1
    env = KEYWORDS[i * 2 + 1]
    return "require" if requiressl_fallback?(env)
    env == "-" ? "" : ENV.fetch(env, "")
  end

  # Where to connect: hostaddr, else host; a host starting with "/" is a
  # unix socket directory. libpq's default is its socket directory, /tmp.
  def host
    h = setting("hostaddr")
    h = setting("host") if h == ""
    h == "" ? "/tmp" : h
  end

  def port
    p = setting("port")
    return 5432 if p == ""
    n = port_number(p)
    raise_bad("invalid port number") if n < 0
    n
  end

  # As libpq's pqParseIntParam reads it (strtol: blanks, a sign, digits,
  # blanks), then 1 to 65535; -1 otherwise.
  def port_number(p)
    n = p.bytesize
    i = 0
    i += 1 while i < n && space?(p.getbyte(i))
    sign = i < n && p.getbyte(i) == 45 ? -1 : 1
    i += 1 if i < n && (p.getbyte(i) == 43 || p.getbyte(i) == 45)
    d = i
    v = 0
    while i < n && p.getbyte(i) >= 48 && p.getbyte(i) <= 57
      v = v * 10 + p.getbyte(i) - 48 if v <= 65535
      i += 1
    end
    return -1 if i == d
    i += 1 while i < n && space?(p.getbyte(i))
    v = v * sign
    i == n && v >= 1 && v <= 65535 ? v : -1
  end

  # libpq takes hostaddr only as a numeric address: IPv6, or IPv4 in one
  # to four dotted parts.
  def numeric_address?(a)
    v6 = a.include?(":")
    return false if !v6 && (a.split(".", -1).length > 4 || a.split(".", -1).include?(""))
    i = 0
    while i < a.bytesize
      b = a.getbyte(i)
      break if v6 && b == 37
      hex = (b >= 97 && b <= 102) || (b >= 65 && b <= 70)
      return false if !((b >= 48 && b <= 57) || b == 46 || (v6 && (b == 58 || hex)))
      i += 1
    end
    i > 0
  end

  # libpq takes the operating system's user name; this reads $USER.
  def user
    u = setting("user")
    u = ENV.fetch("USER", "") if u == ""
    u == "" ? "postgres" : u
  end

  def dbname
    d = setting("dbname")
    d == "" ? user : d
  end

  def password
    setting("password")
  end

  # Name/value pairs for the StartupMessage, so the server applies them
  # with no SET round trip: options (e.g. "-c TimeZone=UTC") and
  # application_name (even "", as in libpq), else fallback_application_name.
  def startup_params
    out = [""]
    out.delete_at(0)
    o = setting("options")
    if o != ""
      out.push("options")
      out.push(o)
    end
    app = present?("application_name") ? setting("application_name") : setting("fallback_application_name")
    if app != ""
      out.push("application_name")
      out.push(app)
    end
    out
  end

  # The five-argument form checks only sslmode from the environment.
  def check_sslmode!
    check_limit!(SSLMODE_LIMIT)
  end

  # Values are never repeated: a password's raw "&" and "=" can put its
  # tail into any setting.
  def check_limit!(limit)
    eq = limit.index("=").to_i
    key = limit[0, eq]
    return if !present?(key)
    allowed = limit[eq + 1, limit.length - eq - 1]
    v = setting(key)
    v = v.downcase if key == "replication" || key == "client_encoding"
    raise_bad(key + " is empty") if v == "" && NOT_EMPTY.include?(key)
    return if v == "" || allowed.split(",").include?(v)
    raise_bad(key + " is not supported yet") if allowed == ""
    raise_bad("this " + key + " value is not supported yet (supported: " + allowed + ")" + tls_note(key))
  end
  private :check_limit!

  # Refuse, before any socket opens, what this client can't honor yet.
  def check!
    LIMITS.each { |limit| check_limit!(limit) }
    if setting("sslrootcert") == "system"
      raise_bad("sslrootcert=system is not supported yet" + tls_note("ssl"))
    end
    # Startup sends client_encoding=UTF8 after options, and the server
    # applies it last, so any other value there would be ignored.
    option_settings(setting("options")).each do |s|
      eq = s.include?("=") ? s.index("=").to_i : s.length
      next if s[0, eq].downcase.tr("-", "_") != "client_encoding"
      v = eq < s.length ? s[eq + 1, s.length - eq - 1].downcase : ""
      raise_bad("client_encoding in options is not supported (UTF8 only)") if !UTF8_NAMES.split(",").include?(v)
    end
    ["host", "hostaddr", "port"].each do |key|
      raise_bad("multi-host lists are not supported yet (" + key + ")") if setting(key).include?(",")
    end
    a = setting("hostaddr")
    raise_bad("hostaddr is not a numeric IP address") if a != "" && !numeric_address?(a)
    port
    nil
  end

  # The settings in `options`, read as the server reads them: words split
  # at blanks, where a backslash keeps the next byte, then its switches:
  # "-c name=value", "-cname=value", "-ec name=value", "--name=value".
  # Each is "name=value"; the server compares names without case and
  # reads "-" as "_".
  def option_settings(o)
    words = [""]
    words.delete_at(0)
    n = o.bytesize
    i = 0
    while i < n
      if space?(o.getbyte(i))
        i += 1
        next
      end
      w = "".b
      esc = false
      while i < n && (esc || !space?(o.getbyte(i)))
        b = o.getbyte(i)
        if !esc && b == 92
          esc = true
        else
          esc = false
          w << b
        end
        i += 1
      end
      words.push(w.force_encoding("UTF-8"))
    end
    out = [""]
    out.delete_at(0)
    i = 0
    while i < words.length
      w = words[i]
      i += 1
      break if w == "--"
      next if w.bytesize < 2 || w.getbyte(0) != 45
      j = 1
      while j < w.bytesize
        f = w.getbyte(j)
        j += 1
        next if !ARG_SWITCHES.include?(f)
        arg = w.byteslice(j, w.bytesize - j)
        if arg == "" && i < words.length
          arg = words[i]
          i += 1
        end
        out.push(arg) if f == 99 || f == 45
        break
      end
    end
    out
  end

  def tls_note(key)
    return "" if !key.start_with?("ssl")
    "; TLS is not implemented: prefer and allow connect without it, as libpq does when the server refuses SSL"
  end

  def raise_bad(message)
    raise PG::ConnectionBad.new("pg: " + message, PgErrorResult.new(""))
  end

  # -- key=value ------------------------------------------------------------

  def space?(b)
    b == 32 || (b >= 9 && b <= 13)
  end

  # libpq's conninfo_parse: blanks separate pairs and may surround "=";
  # a value is bare or single-quoted, and a backslash escapes the next
  # byte in either.
  def parse_pairs(s)
    n = s.bytesize
    i = 0
    while i < n
      if space?(s.getbyte(i))
        i += 1
        next
      end
      k = i
      i += 1 while i < n && s.getbyte(i) != 61 && !space?(s.getbyte(i))
      key = s.byteslice(k, i - k)
      i += 1 while i < n && space?(s.getbyte(i))
      # Offsets, not text: an unquoted password's tail would read as a keyword.
      raise_bad("missing \"=\" after offset " + k.to_s + " in the connection string") if i >= n || s.getbyte(i) != 61
      raise_bad("invalid connection option at offset " + k.to_s + " in the connection string") if slot(key) < 0 && key != "requiressl"
      i += 1
      i += 1 while i < n && space?(s.getbyte(i))
      quoted = i < n && s.getbyte(i) == 39
      i += 1 if quoted
      # One buffer, a byte appended at a time: String#+ would copy the
      # value so far for each byte.
      val = "".b
      while true
        if i >= n
          raise_bad("unterminated quoted string in the connection string") if quoted
          break
        end
        b = s.getbyte(i)
        i += 1
        break if (quoted && b == 39) || (!quoted && space?(b))
        if b == 92
          val << s.getbyte(i) if i < n
          i += 1
        else
          val << b
        end
      end
      set(key, val.force_encoding("UTF-8"))
    end
  end

  # -- URI ------------------------------------------------------------------

  # libpq's conninfo_uri_parse_options:
  # scheme://[user[:password]@][host][:port][,...][/dbname][?key=value&...]
  def parse_uri(s, p)
    n = s.bytesize
    q = p
    q += 1 while q < n && s.getbyte(q) != 64 && s.getbyte(q) != 47
    if q < n && s.getbyte(q) == 64
      c = p
      c += 1 while c < q && s.getbyte(c) != 58
      set("user", decode(s.byteslice(p, c - p), "user")) if c > p
      set("password", decode(s.byteslice(c + 1, q - c - 1), "password")) if q > c + 1
      p = q + 1
    end
    hosts = "".b
    ports = "".b
    term = 0
    while true
      if p < n && s.getbyte(p) == 91
        h = p + 1
        p = h
        p += 1 while p < n && s.getbyte(p) != 93
        raise_bad("invalid URI: no \"]\" after the IPv6 host") if p >= n
        raise_bad("invalid URI: empty IPv6 host") if p == h
        hosts << s.byteslice(h, p - h)
        p += 1
        term = p < n ? s.getbyte(p) : 0
        raise_bad("invalid URI: unexpected character after the IPv6 host") if p < n && term != 58 && term != 47 && term != 63 && term != 44
      else
        h = p
        p += 1 while p < n && s.getbyte(p) != 58 && s.getbyte(p) != 47 && s.getbyte(p) != 63 && s.getbyte(p) != 44
        hosts << s.byteslice(h, p - h)
        term = p < n ? s.getbyte(p) : 0
      end
      if term == 58
        p += 1
        h = p
        p += 1 while p < n && s.getbyte(p) != 47 && s.getbyte(p) != 63 && s.getbyte(p) != 44
        ports << s.byteslice(h, p - h)
        term = p < n ? s.getbyte(p) : 0
      end
      break if term != 44
      p += 1
      hosts << ","
      ports << ","
    end
    set("host", decode(hosts, "host")) if hosts != ""
    set("port", decode(ports, "port")) if ports != ""
    if term == 47
      p += 1
      h = p
      p += 1 while p < n && s.getbyte(p) != 63
      set("dbname", decode(s.byteslice(h, p - h), "dbname")) if p > h
      term = p < n ? 63 : 0
    end
    parse_query(s, p + 1) if term == 63
  end

  # libpq's conninfo_uri_parse_params: key=value pairs split on "&",
  # each part percent-decoded once; "+" stays "+".
  def parse_query(s, p)
    n = s.bytesize
    while p < n
      k = p
      eq = -1
      while p < n && s.getbyte(p) != 38
        if s.getbyte(p) == 61
          raise_bad("invalid URI: extra \"=\" in the query parameter at offset " + k.to_s) if eq >= 0
          eq = p
        end
        p += 1
      end
      raise_bad("invalid URI: missing \"=\" in the query parameter at offset " + k.to_s) if eq < 0
      key = decode(s.byteslice(k, eq - k), "query parameter name")
      # Offsets, not text, until the key is a known keyword: a password's
      # raw "&" and "=" would make its tail read as a key.
      bad = "invalid URI query parameter at offset " + k.to_s
      raise_bad(bad) if slot(key) < 0 && key != "requiressl" && key != "ssl"
      val = decode(s.byteslice(eq + 1, p - eq - 1), key)
      if key == "ssl"
        raise_bad(bad) if val != "true"
        key = "sslmode"
        val = "require"
      end
      set(key, val)
      p += 1
    end
  end

  # RFC 3986 percent-decoding, as libpq's conninfo_uri_decode: %XX only,
  # never %00, and no form-style "+" to space. Since libpq 17, raw
  # spaces around a part are dropped and one inside it is refused.
  def decode(raw, what)
    out = "".b
    n = raw.bytesize
    i = 0
    i += 1 while i < n && raw.getbyte(i) == 32
    while i < n && raw.getbyte(i) != 32
      b = raw.getbyte(i)
      if b != 37
        out << b
        i += 1
        next
      end
      hi = i + 1 < n ? hex(raw.getbyte(i + 1)) : -1
      lo = i + 2 < n ? hex(raw.getbyte(i + 2)) : -1
      raise_bad("invalid URI: bad percent-encoding in the " + what) if hi < 0 || lo < 0
      raise_bad("invalid URI: %00 in the " + what) if hi == 0 && lo == 0
      out << (hi * 16 + lo)
      i += 3
    end
    i += 1 while i < n && raw.getbyte(i) == 32
    raise_bad("invalid URI: a space in the " + what + " (write it as %20)") if i < n
    out.force_encoding("UTF-8")
  end

  def hex(b)
    return b - 48 if b >= 48 && b <= 57
    return b - 55 if b >= 65 && b <= 70
    return b - 87 if b >= 97 && b <= 102
    -1
  end
end
