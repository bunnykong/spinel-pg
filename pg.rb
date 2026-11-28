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
  # The pg gem's forms, plus the positional one this client began with:
  #
  #   PG.connect("postgres://app@db.internal/app?application_name=web")
  #   PG.connect("host=db dbname=app", options: "-c TimeZone=UTC")
  #   PG.connect(host: "db", port: 5432, dbname: "app", user: "app")
  #   PG.connect({"host" => "db", "dbname" => "app"})
  #   PG.connect("127.0.0.1", 5432, "app", "app", "secret")
  #
  # Keywords override the string's settings; PG* variables fill what
  # neither gives (pg/conninfo.rb). The positional form takes no
  # settings from the environment, as before.
  def self.connect(conninfo = "", port = -1, database = "", user = "", password = "", **settings)
    if port >= 0
      none = [""]
      none.delete_at(0)
      return PG.open(PgTransport.new(conninfo, port), user, database, password, none, conninfo, port)
    end
    info = PgConnInfo.from_args(conninfo, settings)
    info.check!
    PG.open(PgTransport.new(info.host, info.port), info.user, info.dbname, info.password, info.startup_params, info.host, info.port)
  end

  # host and port are for inspect.
  def self.open(t, user, database, password, startup_params, host, port)
    nonce = PgRand.sp_crypto_random_b64url(18)
    c = PgClientCore.new(t, user, database, password, nonce, host, port, startup_params)
    c.connect!
    c
  end
end
