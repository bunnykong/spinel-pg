# Five positional arguments alone are spinel-pg's own form. Exercise
# PG.connect on both runtimes, stopping just before it opens a socket.
# CRuby only needs to accept the declarations in pg/sock.
module PgSock
  def self.ffi_func(name, args, result)
  end
end

module PgRand
  def self.ffi_func(name, args, result)
  end
end

require "pg"

class TransportReached < StandardError
end

class PgTransport
  def initialize(host, port)
    raise "wrong destination" unless host == "db" && port == 5432
    raise TransportReached, "transport"
  end
end

def connect_result(five)
  result = ""
  begin
    if five
      PG.connect("db", 5432, "app", "u", "pw")
    else
      PG.connect(host: "db")
    end
  rescue PG::ConnectionBad => e
    result = e.message
  rescue TransportReached
    result = "transport"
  end
  result
end

ENV.keys.each { |key| ENV.delete(key) if key.start_with?("PG") }
ENV["PGSSLMODE"] = "require"
tls = connect_result(false)
ENV["PGSSLMODE"] = ""
empty = connect_result(false)
raise "expected TLS refusal" unless tls.include?("TLS is not implemented")
raise "expected empty mode refusal" unless empty.include?("sslmode is empty")

# Each would change or refuse a connection that read the full environment.
ENV["PGHOSTADDR"] = "192.0.2.1"
ENV["PGSERVICE"] = "unused"
ENV["PGSSLROOTCERT"] = "system"
ENV["PGCHANNELBINDING"] = "require"
["unset", "disable", "allow", "prefer", "require", "verify-ca", "verify-full", "", "bogus"].each do |mode|
  ENV.delete("PGSSLMODE")
  ENV["PGSSLMODE"] = mode unless mode == "unset"
  ["unset", "1", "1x", "0", ""].each do |legacy|
    ENV.delete("PGREQUIRESSL")
    ENV["PGREQUIRESSL"] = legacy unless legacy == "unset"
    want = "transport"
    want = tls if ["require", "verify-ca", "verify-full", "bogus"].include?(mode)
    want = tls if mode == "unset" && (legacy == "1" || legacy == "1x")
    want = empty if mode == ""
    label = "five PGSSLMODE=" + mode + " PGREQUIRESSL=" + legacy
    raise "failed: " + label unless connect_result(true) == want
    puts label + " true"
  end
end
