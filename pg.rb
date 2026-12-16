# pg — a pure spinel-Ruby PostgreSQL client (protocol v3, simple and
# extended query) over sp_net sockets. Auth: trust, cleartext password,
# SCRAM-SHA-256 (pure-Ruby SHA-256/HMAC/PBKDF2 — sp_crypto's
# strlen-based params can't carry SCRAM's raw binary keys).
#
#   conn = PG.connect("127.0.0.1", 5432, "mastodon", "app", "secret")
#   r = conn.exec("SELECT id, name FROM users")
#   r.ntuples, r.fields, r.getvalue(0, 1)   # nil for NULL
#   r = conn.exec_params("SELECT name FROM users WHERE id = $1", ["7"])
require "pg/wire"
require "pg/scram"
require "pg/client"
require "pg/sock"
require "pg/connection"
require "pg/conninfo"

module PG
  # The pg gem's forms, plus the five-argument one this client began with:
  #
  #   PG.connect("postgres://app@db.internal/app?application_name=web")
  #   PG.connect("host=db dbname=app", options: "-c TimeZone=UTC")
  #   PG.connect(host: "db", port: 5432, dbname: "app", user: "app")
  #   PG.connect({"host" => "db", "dbname" => "app"})
  #   PG.connect("db", 5432)       # the gem's order: host, port, options, tty, dbname, user, password
  #   PG.connect("127.0.0.1", 5432, "app", "app", "secret")   # five: host, port, dbname, user, password
  #   PG.connect(url) { |conn| ... }   # closes conn, returns the block's value
  #
  # Keywords override the arguments; PG* variables fill what neither
  # gives (pg/conninfo.rb). libpq has no five-argument form. For ours
  # we check only PGSSLMODE and its fallback PGREQUIRESSL so we can
  # refuse a connection that requires TLS.
  def self.connect(*args, **settings, &block)
    c = start(args, settings)
    return c if block.nil?
    with_client(c, block)
  end

  # Spinel note: on 862f66d a block's value held in a local, or a yield
  # inside begin/ensure, beside the plain return of c, miscompiles; a
  # separate method calling the block keeps the two return types apart.
  def self.with_client(c, block)
    begin
      block.call(c)
    ensure
      c.close
    end
  end

  def self.start(args, settings)
    if args.length == 5 && settings.empty? && !args[4].is_a?(Hash)
      none = [""]
      none.delete_at(0)
      info = PgConnInfo.new.set("port", args[1].to_s)
      info.check_sslmode!
      port = info.port
      return open_client(PgTransport.new(args[0].to_s, port), args[3].to_s, args[2].to_s, args[4].to_s, none, args[0].to_s, port)
    end
    info = PgConnInfo.from_args(args, settings)
    info.check!
    open_client(PgTransport.new(info.host, info.port), info.user, info.dbname, info.password, info.startup_params, info.host, info.port)
  end

  # host and port are for inspect.
  def self.open_client(t, user, database, password, startup_params, host, port)
    nonce = PgRand.sp_crypto_random_b64url(18)
    copy_seed = PgRand.sp_crypto_random_b64url(18)
    c = PgClientCore.new(t, user, database, password, nonce, host, port, startup_params, copy_seed)
    c.connect!
    c
  end
  private_class_method :start, :with_client, :open_client
end
