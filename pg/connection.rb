# The real transport: TCP to a PostgreSQL server over sp_net, or its
# unix socket when host is a directory, as in libpq. Same duck as the
# scripted test transport (write / read_some / close).
require "pg/sock"
require "pg/wire"
require "pg/errors"

class PgTransport
  def initialize(host, port)
    @host = host
    @port = port
    @closed = false
    if host.start_with?("/")
      path = host + "/.s.PGSQL." + port.to_s
      @fd = PgSock.sp_net_unix_connect(path)
    else
      path = host + ":" + port.to_s
      @fd = PgSock.sp_net_connect(host, port)
    end
    if @fd < 0
      raise PG::ConnectionBad.new("pg: cannot connect to " + path, PgErrorResult.new(""))
    end
  end

  def fd
    @fd
  end

  def inspect
    base = PgWire.inspect_text(to_s)
    suffix = ""
    if base.end_with?(">")
      base = base.byteslice(0, base.bytesize - 1)
      suffix = ">"
    end
    if @closed || @host.nil?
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
    if !@fd.nil?
      out = out + " fd=" + @fd.to_s
    end
    out + suffix
  end

  def pretty_print(q)
    q.text(inspect)
  end

  def write(data)
    PgSock.sp_net_write_bytes(@fd, data, data.bytesize)
  end

  def read_some(max)
    PgSock.sp_net_recv_some(@fd, max)
  end

  def close
    @closed = true
    PgSock.sp_net_close(@fd)
  end
end
