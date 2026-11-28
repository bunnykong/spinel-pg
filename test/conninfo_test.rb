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

leaks = [
  "postgresql://u:PLACEHOLDER-PW@[::1", "postgresql://u:PLACEHOLDER-PW%zz@h", "postgresql://u:PLACEHOLDER-PW%00@h",
  "postgresql://u:PLACEHOLDER-PW@h/d?bogus=1", "postgresql://u:PLACEHOLDER-PW@h/d?sslmode",
  "postgresql://h/d?password=PLACEHOLDER-PW%zz", "password='PLACEHOLDER-PW", "password=PLACEHOLDER PW",
  "password=PLACEHOLDER PW=x", "postgresql://u:PLACEHOLDER PW@h",
]
leaks.each_with_index do |s, n|
  msg = ""
  begin
    PG.parse_conninfo(s)
  rescue PG::ConnectionBad => e
    msg = e.message
  end
  ci_check("no_leak_" + n.to_s, msg.start_with?("pg: ") && !msg.include?("PLACEHOLDER") && !msg.include?("PW"))
end
