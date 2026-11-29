# Checks test/support/conninfo_cases.rb against libpq itself, through
# the pg gem, on CRuby. It loads the gem, not this package:
#
#   ruby test/support/conninfo_oracle.rb
require "pg"
require_relative "conninfo_cases"

$failed = 0
$checked = 0

def oracle_check(what, input, want, got)
  $checked += 1
  return if want == got
  $failed += 1
  puts "MISMATCH " + what + " " + input.inspect + "\n  table:  " + want + "\n  libpq:  " + got
end

def libpq_parse(input)
  pairs = PG::Connection.conninfo_parse(input).select { |h| h[:val] }
  pairs.map { |h| h[:keyword] + "=[" + h[:val] + "]" }.join(" ").force_encoding("UTF-8")
rescue PG::Error
  "error"
end

i = 0
while i < CONNINFO_CASES.length
  oracle_check("parse", CONNINFO_CASES[i], CONNINFO_CASES[i + 1], libpq_parse(CONNINFO_CASES[i]))
  i += 2
end

puts "conninfo oracle: " + ($checked - $failed).to_s + "/" + $checked.to_s + " cases match libpq " + PG.library_version.to_s
exit($failed == 0 ? 0 : 1)
