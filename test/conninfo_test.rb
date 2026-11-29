# Connection settings, dual-runtime. PG.parse_conninfo against what
# libpq 18's PQconninfoParse returns for each case (the table is in
# test/support/conninfo_cases.rb, which test/support/conninfo_oracle.rb
# checks against libpq), then what is redacted. Passwords are
# placeholders.
require "pg/conninfo"
require_relative "support/conninfo_cases"

def ci_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def ci_render(info)
  out = [""]
  out.delete_at(0)
  info.keys.each { |k| out.push(k + "=[" + info[k].to_s + "]") }
  out.join(" ")
end

def ci_parse(input)
  r = "error"
  begin
    r = ci_render(PG.parse_conninfo(input))
  rescue PG::ConnectionBad
    r = "error"
  end
  r
end

# -- parsing: every case in the table ------------------------------------

mismatches = 0
i = 0
while i < CONNINFO_CASES.length
  got = ci_parse(CONNINFO_CASES[i])
  if got != CONNINFO_CASES[i + 1]
    puts "MISMATCH " + CONNINFO_CASES[i] + " => " + got
    mismatches += 1
  end
  i += 2
end
ci_check("parse_cases_" + (CONNINFO_CASES.length / 2).to_s, mismatches == 0)

info = PG.parse_conninfo("postgresql://app@db/app")
ci_check("unset_is_nil", info["password"].nil? && info["host"] == "db")
ci_check("keyword_order", info.keys.join(",") == "user,dbname,host")
changed = PG.parse_conninfo("password=PLACEHOLDER-PW host=h")
changed.keys.each { |k| k.upcase! }
ci_check("keys_are_copies", changed.keys.join(",") == "password,host" && !changed.inspect.include?("PLACEHOLDER") &&
  PG.parse_conninfo("password=x")["password"] == "x")

# -- secrets stay out of inspect and error messages ------------------------

secret = PG.parse_conninfo("postgresql://u:PLACEHOLDER-PW@h/d?sslpassword=PLACEHOLDER-KEY")
shown = secret.inspect
ci_check("inspect_redacts", !shown.include?("PLACEHOLDER") && shown.include?("password=[redacted]") &&
  shown.include?("sslpassword=[redacted]") && shown.include?("host=\"h\""))
ci_check("to_s_redacts", !secret.to_s.include?("PLACEHOLDER"))

class CiPrinter
  def initialize
    @s = ""
  end

  def text(s)
    @s = @s + s
  end

  def s
    @s
  end
end
q = CiPrinter.new
secret.pretty_print(q)
ci_check("pretty_print_redacts", q.s == shown)

# Every parser error, each reached with a marker password (MARKA, MARKB
# its parts), and the fixed text that shows which path raised. No part
# of the marker may appear in the message.
leaks = [
  "password=MARKA MARKB", "missing \"=\" after offset",
  "password=MARKA MARKB=1", "invalid connection option at offset",
  "password='MARKA", "unterminated quoted string",
  "password=MARKA\0MARKB", "a NUL byte in password",
  "postgresql://u:MARKA@[::1", "no \"]\" after the IPv6 host",
  "postgresql://u:MARKA@[]/d", "empty IPv6 host",
  "postgresql://u:MARKA@[::1]x/d", "unexpected character after the IPv6 host",
  "postgresql://u:MARKA@[::1]\0/d?sslmode=verify-full", "unexpected character after the IPv6 host",
  "postgresql://MARKA%zz@h", "bad percent-encoding in the user",
  "postgresql://u:MARKA%zz@h", "bad percent-encoding in the password",
  "postgresql://u:MARKA%00@h", "%00 in the password",
  "postgresql://u:MARKA MARKB@h", "a space in the password",
  "postgresql://MARKA%zz/d", "bad percent-encoding in the host",
  "postgresql://h:MARKA%zz/d", "bad percent-encoding in the port",
  "postgresql://h/MARKA%zz", "bad percent-encoding in the dbname",
  "postgresql://h/d?MARKA%zz=1", "bad percent-encoding in the query parameter name",
  "postgresql://h/d?MARKA MARKB=1", "a space in the query parameter name",
  "postgresql://h/d?password=MARKA%zz", "bad percent-encoding in the password",
  "postgresql://h/d?password=MARKA%00", "%00 in the password",
  "postgresql://h/d?password=MARKA MARKB", "a space in the password",
  "postgresql://h/d?password=MARKA=MARKB", "extra \"=\" in the query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB", "missing \"=\" in the query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=1", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=1%zz", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=a b", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&MARKB=a%00b", "invalid URI query parameter at offset",
  "postgresql://u:MARKA?MARKB=1", "invalid URI query parameter at offset",
  "postgresql://h/d?password=MARKA&ssl=MARKB", "invalid URI query parameter at offset",
  "requiressl=1\0MARKA", "a NUL byte in requiressl",
  "postgresql://h/d?requiressl=1\0MARKA", "a NUL byte in requiressl",
]
i = 0
while i < leaks.length
  msg = ""
  begin
    PG.parse_conninfo(leaks[i])
  rescue PG::ConnectionBad => e
    msg = e.message
  end
  ci_check("no_leak_" + (i / 2).to_s, msg.start_with?("pg: ") && msg.include?(leaks[i + 1]) && !msg.include?("MARK"))
  i += 2
end
ci_check("raw_nul_rejected", ci_parse("host=a\0b") == "error" && ci_parse("host=ab") == "host=[ab]")

# requiressl is checked as given, before it becomes sslmode=require.
ci_check("nul_after_alias_rejected", ci_parse("requiressl=1\0tail") == "error" &&
  ci_parse("requiressl=1") == "sslmode=[require]" && ci_parse("requiressl=0") == "sslmode=[prefer]")

# -- a long value parses in linear time ------------------------------------

# A key=value string and a URI with values of about n bytes: plain,
# escaped, percent-encoded, and a list of n / 2 hosts. String#+ per
# byte made 64 KiB cost about 2 GiB of copying.
def ci_long(n)
  ["options=" + ("a" * n) + " application_name='" + ("b\\'" * (n / 3)) + "'",
    "postgresql://" + ("h," * (n / 2)) + "h/d?options=" + ("c%41" * (n / 4))]
end

# CPU seconds for the best of 5 parses of both, so other processes and
# a collection in one run don't count.
def ci_seconds(inputs)
  best = 1000.0
  k = 0
  while k < 5
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    PG.parse_conninfo(inputs[0])
    PG.parse_conninfo(inputs[1])
    t = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    best = t if t < best
    k += 1
  end
  best
end

long = ci_long(65536)
kv = PG.parse_conninfo(long[0])
uri = PG.parse_conninfo(long[1])
ci_check("long_values_parse", kv["options"] == "a" * 65536 && kv["application_name"] == "b'" * 21845 &&
  uri["host"].bytesize == 65537 && uri["options"] == "cA" * 16384)
# 16 times the bytes: about 16 times as long when linear, 256 when quadratic.
short_s = ci_seconds(ci_long(4096))
long_s = ci_seconds(long)
ci_check("long_values_linear", long_s < short_s * 32 + 0.005)
