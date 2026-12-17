# Optional CRuby checks with Active Support installed. Run both from
# the checkout, loading the driver first and then the pg gem:
#
#   ruby -I. test/support/conninfo_rails_cases.rb
#   ruby test/support/conninfo_oracle.rb --active-support
require "active_support/core_ext/hash/indifferent_access"
require "active_support/ordered_options"

# Both orders, with and without a parsed mode. Each Rails Hash is
# followed by its plain to_h, whose keys the gem converts to Symbols.
# Optional fields give this driver's keyword mode and PGREQUIRESSL.
def each_rails_sslmode
  ["0", "1"].each do |legacy|
    mode = legacy == "0" ? "require" : "disable"
    legacy_mode = legacy == "0" ? "prefer" : "require"
    input = legacy == "0" ? "host=db sslmode=disable" : "postgres://db/app?sslmode=require"
    [input, "host=db"].each do |s|
      plain = s == input ? legacy_mode : mode
      a = {requiressl: legacy, sslmode: mode}.with_indifferent_access
      b = {sslmode: mode, requiressl: legacy}.with_indifferent_access
      yield s, a, mode
      yield s, a.to_h, plain, mode
      yield s, b, legacy_mode
      yield s, b.to_h, legacy_mode

      # Only child entries survive transform_keys. to_h includes the
      # parent first. An unrelated child entry must not change the mode.
      [false, true].each do |app|
        x = ActiveSupport::InheritableOptions.new({requiressl: legacy})
        x[:sslmode] = mode
        y = ActiveSupport::InheritableOptions.new({sslmode: mode})
        y[:requiressl] = legacy
        x[:application_name] = "web" if app
        y[:application_name] = "web" if app
        yield s, x, mode
        yield s, x.to_h, plain
        yield s, y, legacy_mode
        yield s, y.to_h, legacy_mode
      end
    end
  end
  a = {requiressl: "0", sslmode: "require"}.with_indifferent_access
  yield "postgres://db/app?sslmode=require", a, "require", nil, "1"
end

if $PROGRAM_NAME == __FILE__
  require "pg/conninfo"

  def resolved_mode(*args, **settings)
    PgConnInfo.from_args(args, settings)["sslmode"]
  end

  checked = 0
  ENV.delete("PGSSLMODE")
  each_rails_sslmode do |input, hash, want, keyword_mode, legacy_env|
    ENV["PGREQUIRESSL"] = legacy_env
    expected = [want, keyword_mode || want]
    got = [resolved_mode(input, hash), resolved_mode(input, **hash)]
    raise "#{input} #{hash.class} #{hash.inspect}: wanted #{expected.inspect}, got #{got.inspect}" unless got == expected
    checked += 2
  end
  puts "#{checked} Rails sslmode checks passed"
end
