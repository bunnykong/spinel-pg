# PG.parse_conninfo cases: an input, then what libpq 18's PQconninfoParse
# returns for it (the given keywords in libpq's order, as key=[value]),
# or "error" when libpq refuses it. test/support/conninfo_oracle.rb
# checks every expectation against libpq through the pg gem;
# test/conninfo_test.rb checks PG.parse_conninfo against them on CRuby
# and Spinel. Passwords are placeholders.
CONNINFO_CASES = [
  # postgres:// and postgresql:// URIs
  "postgresql://", "",
  "postgres://", "",
  "postgresql://localhost", "host=[localhost]",
  "postgresql://localhost:5433", "host=[localhost] port=[5433]",
  "postgresql://localhost/mydb", "dbname=[mydb] host=[localhost]",
  "postgresql://app@localhost", "user=[app] host=[localhost]",
  "postgresql://app:pw@localhost", "user=[app] password=[pw] host=[localhost]",
  "postgresql://app:p%2Bw+x@db/app", "user=[app] password=[p+w+x] dbname=[app] host=[db]",
  "postgresql://app:p%40ss@db/app", "user=[app] password=[p@ss] dbname=[app] host=[db]",
  "postgresql://app:p@ss@db/app", "user=[app] password=[p] dbname=[app] host=[ss@db]",
  "postgresql://app:@db/app", "user=[app] dbname=[app] host=[db]",
  "postgresql://:pw@db", "password=[pw] host=[db]",
  "postgresql://app:a:b@db", "user=[app] password=[a:b] host=[db]",
  "postgresql://app:a/b@db/app", "dbname=[b@db/app] host=[app] port=[a]",
  "postgresql://[::1]:5433/app", "dbname=[app] host=[::1] port=[5433]",
  "postgresql://[::1]/app", "dbname=[app] host=[::1]",
  "postgresql://[2001:db8::1]", "host=[2001:db8::1]",
  "postgresql://[::1", "error",
  "postgresql://[]/app", "error",
  "postgresql://[::1]x/app", "error",
  "postgresql://[::1],[::2]:5433", "host=[::1,::2] port=[,5433]",
  "postgresql:///app?host=/var/run/postgresql", "dbname=[app] host=[/var/run/postgresql]",
  "postgresql://%2Ftmp/app", "dbname=[app] host=[/tmp]",
  "postgresql:///app", "dbname=[app]",
  "postgresql://db/app?application_name=web&options=-c%20TimeZone%3DUTC", "dbname=[app] host=[db] options=[-c TimeZone=UTC] application_name=[web]",
  "postgresql://db/app?options=-c%20search_path%3Dapp%2Cpublic", "dbname=[app] host=[db] options=[-c search_path=app,public]",
  "postgresql://db/app?sslmode=disable", "dbname=[app] host=[db] sslmode=[disable]",
  "postgresql://db/app?ssl=true", "dbname=[app] host=[db] sslmode=[require]",
  "postgresql://db/app?ssl=false", "error",
  "postgresql://db/app?requiressl=1", "dbname=[app] host=[db] sslmode=[require]",
  "postgresql://db/app?bogus=1", "error",
  "postgresql://db/app?sslmode", "error",
  "postgresql://db/app?a=b=c", "error",
  "postgresql://db/app?port=1&port=2", "dbname=[app] host=[db] port=[2]",
  "postgresql://db/app?", "dbname=[app] host=[db]",
  "postgresql://db/app?application_name=x&", "dbname=[app] host=[db] application_name=[x]",
  "postgresql://db/app?application_name=x&&port=1", "error",
  "postgresql://db/app?=x", "error",
  "postgresql://db/app?password=pw&tail=1", "error",
  "postgresql://db/app?ssl=true&sslmode=disable", "dbname=[app] host=[db] sslmode=[disable]",
  "postgresql://db/app?ssl=%74rue", "dbname=[app] host=[db] sslmode=[require]",
  "postgresql://h1,h2:5433/app", "dbname=[app] host=[h1,h2] port=[,5433]",
  "postgresql://h1:5432,h2:5433", "host=[h1,h2] port=[5432,5433]",
  "postgresql://db:/app", "dbname=[app] host=[db]",
  "postgresql://app:p%zz@db", "error",
  "postgresql://app:p%0@db", "error",
  "postgresql://app:p%00@db", "error",
  "postgresql://app:p%@db", "error",
  "postgresql://db/my%20db", "dbname=[my db] host=[db]",
  "postgresql://db/a/b", "dbname=[a/b] host=[db]",
  "postgresql://db/app?host=%2Ftmp&port=5499", "dbname=[app] host=[/tmp] port=[5499]",
  "postgresql://us%C3%A9r@db/app", "user=[usér] dbname=[app] host=[db]",
  "postgresql://db/app?application_name=a%2Bb", "dbname=[app] host=[db] application_name=[a+b]",
  "postgresql://db/app?application_name=a+b", "dbname=[app] host=[db] application_name=[a+b]",
  "postgresql://db/app?Application_Name=x", "error",
  "postgresql://db/app?dbname=other", "dbname=[other] host=[db]",
  "postgresql://db:abc/app", "dbname=[app] host=[db] port=[abc]",
  "postgresql://d%62:54%33%32/app", "dbname=[app] host=[db] port=[5432]",
  "postgresql://db/app?options=%", "error",
  "postgresql://db/my db", "error",
  "postgresql://db/app ", "dbname=[app] host=[db]",
  "postgresql://db/ ", "dbname=[] host=[db]",
  "postgresql://[::1 ]/app", "dbname=[app] host=[::1]",
  "postgresql://app:p w@db", "error",
  "postgresql://db/app?application_name=a b", "error",
  "postgresql://db/app?application_name= web ", "dbname=[app] host=[db] application_name=[web]",
  "postgresql://db/my\tdb", "dbname=[my\tdb] host=[db]",
  "POSTGRESQL://db", "error",
  "postgresq://db", "error",
  " postgresql://db", "error",
  # key=value strings
  "", "",
  "host=localhost port=5432 dbname=app user=app", "user=[app] dbname=[app] host=[localhost] port=[5432]",
  "host = localhost", "host=[localhost]",
  "password='p w'", "password=[p w]",
  "password='it\\'s'", "password=[it's]",
  "password=a\\ b", "password=[a b]",
  "password='a\\\\b'", "password=[a\\b]",
  "password=a\\", "password=[a]",
  "password='a\\", "error",
  "host=", "host=[]",
  "host= port=5", "host=[port=5]",
  "password=''", "password=[]",
  "host='a'port=5", "host=[a] port=[5]",
  "dbname=app junk", "error",
  "dbname='app", "error",
  "bogus=1", "error",
  "requiressl=1", "sslmode=[require]",
  "requiressl=0", "sslmode=[prefer]",
  "requiressl=yes", "sslmode=[prefer]",
  " \t host=h \n", "host=[h]",
  "application_name=web options='-c TimeZone=UTC -c search_path=app'", "options=[-c TimeZone=UTC -c search_path=app] application_name=[web]",
  "host=h,h2 port=5432,5433", "host=[h,h2] port=[5432,5433]",
  "dbname=postgresql://db/app", "dbname=[postgresql://db/app]",
  "=x", "error",
  "host=h host=h2", "host=[h2]",
  "sslmode=require", "sslmode=[require]",
  "service=mysvc", "service=[mysvc]",
  "host=db\fport=1", "host=[db] port=[1]",
  "host=d%62", "host=[d%62]",
  "user=usér password=pässword", "user=[usér] password=[pässword]",
]

# One option as a string and as a keyword, the PG* variables, then
# sslmode. "" leaves libpq's default of "prefer" in effect. An empty
# sslmode is refused. Unlike requiressl=0, PGREQUIRESSL=0 sets no mode.
CONNINFO_SSLMODE = [
  "host=db", "", "",
  "host=db", "PGREQUIRESSL=1", "require",
  "host=db", "PGREQUIRESSL=1x", "require",
  "host=db", "PGREQUIRESSL=0", "",
  "host=db", "PGREQUIRESSL=", "",
  "host=db", "PGREQUIRESSL=1;PGSSLMODE=disable", "disable",
  "host=db", "PGREQUIRESSL=1x;PGSSLMODE=allow", "allow",
  "host=db", "PGREQUIRESSL=0;PGSSLMODE=require", "require",
  "host=db", "PGREQUIRESSL=;PGSSLMODE=require", "require",
  "host=db", "PGREQUIRESSL=1;PGSSLMODE=", "refused",
  "sslmode=disable", "PGREQUIRESSL=1", "disable",
  "requiressl=0", "PGREQUIRESSL=1", "prefer",
  "sslmode=", "PGREQUIRESSL=1", "refused",
  "requiressl=", "PGREQUIRESSL=1", "prefer",
  "sslmode=require", "PGREQUIRESSL=0;PGSSLMODE=disable", "require",
  "requiressl=1", "PGREQUIRESSL=0;PGSSLMODE=disable", "require",
]

# An explicit mode stays ahead of either environment variable.
CONNINFO_SSLMODE_ENVS = ["", "PGSSLMODE=require", "PGREQUIRESSL=1", "PGSSLMODE=disable;PGREQUIRESSL=1"]

# The two Hash behaviors that affect the gem's merge, without a Rails
# dependency. conninfo_oracle.rb --active-support also checks Rails itself.
class CiStringKeys < Hash
  def transform_keys(&block)
    super(&block).transform_keys(&:to_s)
  end
end

class CiInheritedOptions < Hash
  def each(&block)
    {requiressl: "0"}.merge(self).each(&block)
  end
end

# Arguments, keywords and the mode libpq reads after the gem's merge.
# A fourth value gives this driver's mode when keywords with a String
# key keep argument order instead.
def each_mixed_sslmode
  url = "postgres://u:p@127.0.0.1:5432/postgres"
  s = "host=127.0.0.1 port=5432 dbname=postgres user=u password=p"
  yield [url + "?sslmode=require"], {requiressl: "1", sslmode: "disable"}, "require"
  yield [s + " sslmode=disable"], {requiressl: "0", sslmode: "require"}, "prefer"

  # In the string alone, the last occurrence wins.
  yield ["sslmode=disable requiressl=1"], {}, "require"
  yield [url + "?requiressl=1&sslmode=disable"], {}, "disable"
  yield ["requiressl=1 sslmode=require requiressl=0"], {}, "prefer"
  yield [url + "?sslmode=disable&requiressl=1&sslmode=allow"], {}, "allow"

  # With no mode in the string, keyword order decides. The gem turns
  # String keys into Symbols, keeping the first position of a repeat.
  yield [], {requiressl: "1", sslmode: "disable"}, "disable"
  yield [], {sslmode: "disable", requiressl: "1"}, "require"
  yield ["host=db"], {requiressl: "0", sslmode: "require"}, "require"
  yield [], {"sslmode" => "allow", requiressl: "1", sslmode: "disable"}, "require", "disable"
  yield [], {"requiressl" => "0", sslmode: "disable", requiressl: "1"}, "disable", "require"
  yield [], {requiressl: "1", "sslmode" => "disable", sslmode: "require"}, "require"

  # Either spelling in the string leaves just sslmode. A keyword
  # sslmode updates it in place, while requiressl goes at the end.
  yield ["requiressl=1"], {sslmode: "disable"}, "disable"
  yield ["sslmode=disable"], {requiressl: "1"}, "require"
  yield ["requiressl=0"], {requiressl: "1", sslmode: "disable"}, "require"
  yield [url + "?requiressl=1"], {sslmode: "require", requiressl: "0"}, "prefer"
  yield ["sslmode=require"], {sslmode: "disable", requiressl: "1"}, "require"
  yield ["sslmode=allow requiressl=0"], {requiressl: "1x", sslmode: "disable"}, "require"
  yield [url + "?requiressl=1&sslmode=disable"], {sslmode: "require", requiressl: "0"}, "prefer"
  yield [url + "?ssl=true"], {requiressl: "0", sslmode: "require"}, "prefer"
  yield ["sslmode=''"], {"requiressl" => "1", "sslmode" => "disable"}, "require", "disable"
  yield ["sslmode=require"], {"requiressl" => "1", sslmode: "require", requiressl: "0"}, "prefer"
  yield ["sslmode=require", {requiressl: "1", sslmode: "disable"}], {}, "require"

  # String keys append after the parsed Symbol. Inherited defaults
  # visible to each are absent from the transformed Hash.
  a = CiStringKeys.new.update("requiressl" => "0", "sslmode" => "require")
  b = CiStringKeys.new.update("requiressl" => "1", "sslmode" => "disable")
  yield [s + " sslmode=disable", a], {}, "require"
  yield [url + "?sslmode=require"], b, "disable"
  child = CiInheritedOptions.new.update(sslmode: "require", application_name: "web")
  yield ["sslmode=disable", child], {}, "require"
  yield ["sslmode=require"], CiInheritedOptions.new.update(application_name: "web"), "require"

  # Forwarded indifferent hashes keep String keys even when the class
  # is lost. Check both calls and the URL with PGREQUIRESSL set.
  yield [s + " sslmode=disable"], a, "require"
  yield [url + "?sslmode=require"], a, "require"

  # Any String key, even an unrelated one, keeps keyword order.
  # The same Hash as a positional argument gets the gem's merge.
  mixed = {requiressl: "0", sslmode: "require", "application_name" => "web"}
  yield ["sslmode=disable"], mixed, "prefer", "require"
  yield ["sslmode=disable", mixed], {}, "prefer"
end

def conninfo_set_env(vars)
  vars.split(";").each do |pair|
    eq = pair.index("=").to_i
    ENV[pair[0, eq]] = pair[eq + 1, pair.length - eq - 1]
  end
end

# Settings resolved for a connection: a string, the PG* variables set
# for it ("NAME=value;..."), then what libpq 18 resolves. host is what
# PQhost reports (host, else hostaddr, else the socket directory);
# <os user> stands for the account's name. A hostaddr keeps libpq's
# connection attempt from failing before it can be read.
CONNINFO_RESOLVE = [
  "", "",
  "host=[/tmp] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "hostaddr=192.0.2.1", "",
  "host=[192.0.2.1] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "hostaddr=192.0.2.1", "PGHOST=/run/pg;PGPORT=5499;PGUSER=envuser;PGPASSWORD=envpw;PGDATABASE=envdb;PGAPPNAME=envapp;PGOPTIONS=-c TimeZone=UTC",
  "host=[/run/pg] port=[5499] user=[envuser] dbname=[envdb] password=[envpw] startup=[options=-c TimeZone=UTC,application_name=envapp]",
  "postgresql://u:pw@h:5433/d?application_name=a&options=-c%20x%3Dy&hostaddr=192.0.2.1", "PGHOST=/run/pg;PGPORT=5499;PGUSER=envuser;PGPASSWORD=envpw;PGDATABASE=envdb;PGAPPNAME=envapp;PGOPTIONS=-c TimeZone=UTC",
  "host=[h] port=[5433] user=[u] dbname=[d] password=[pw] startup=[options=-c x=y,application_name=a]",
  "host='' port='' user='' dbname='' password='' options='' application_name='' hostaddr=192.0.2.1", "PGHOST=/run/pg;PGPORT=5499;PGUSER=envuser;PGPASSWORD=envpw;PGDATABASE=envdb;PGAPPNAME=envapp;PGOPTIONS=-c TimeZone=UTC",
  "host=[192.0.2.1] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "hostaddr=192.0.2.1 fallback_application_name=fb", "PGAPPNAME=envapp",
  "host=[192.0.2.1] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[application_name=envapp]",
  "hostaddr=192.0.2.1 fallback_application_name=fb", "",
  "host=[192.0.2.1] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[application_name=fb]",
  "postgresql://h/?hostaddr=192.0.2.1", "PGDATABASE=envdb",
  "host=[h] port=[5432] user=[<os user>] dbname=[envdb] password=[] startup=[]",
  "postgresql://h?hostaddr=192.0.2.1&user=", "PGUSER=envuser",
  "host=[h] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "hostaddr=192.0.2.1 user=app", "",
  "host=[192.0.2.1] port=[5432] user=[app] dbname=[app] password=[] startup=[]",
  "hostaddr=192.0.2.1", "PGUSER=envuser",
  "host=[192.0.2.1] port=[5432] user=[envuser] dbname=[envuser] password=[] startup=[]",
  "hostaddr=192.0.2.1 port=6000", "PGPORT=5499",
  "host=[192.0.2.1] port=[6000] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "host=/var/run/postgresql hostaddr=192.0.2.1", "PGHOST=/run/pg",
  "host=[/var/run/postgresql] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "application_name='' fallback_application_name=fb hostaddr=192.0.2.1", "PGAPPNAME=envapp",
  "host=[192.0.2.1] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
  "hostaddr=192.0.2.1 fallback_application_name=fb", "PGAPPNAME=",
  "host=[192.0.2.1] port=[5432] user=[<os user>] dbname=[<os user>] password=[] startup=[]",
]

# Settings libpq 18 refuses, with the PG* variables set for each: this
# client refuses them too (check!), never falling back to a default.
CONNINFO_REFUSED = [
  "sslmode=''", "", "sslnegotiation=''", "", "sslcertmode=''", "", "gssencmode=''", "",
  "channel_binding=''", "", "target_session_attrs=''", "", "min_protocol_version=''", "",
  "max_protocol_version=''", "", "load_balance_hosts=''", "", "service=''", "",
  "host=db", "PGSSLMODE=", "host=db", "PGCHANNELBINDING=", "host=db", "PGSERVICE=",
  "host=db sslmode=''", "PGSSLMODE=require", "sslmode=bogus", "", "max_protocol_version=2.0", "",
  "max_protocol_version=bogus", "", "min_protocol_version=3.00", "", "load_balance_hosts=RANDOM", "",
  "hostaddr=localhost", "", "hostaddr=/tmp", "", "hostaddr=1.2.3.4.5", "",
  "port=-1", "", "port=0", "", "port=70000", "", "port=abc", "", "port=' '", "", "port='1 2'", "",
  "port=0x10", "", "port=99999999999", "",
]
