# Prints the code point ranges whose Unicode Script is Han, Hiragana, Katakana or Thai,
# as Ruby's own regex engine (Onigmo) answers \p{...}. Also prints the "word" ranges
# (Alphabetic, Mark, Nd, Pc, Join_Control) for the Python check harness.
# Usage: ruby script_ranges.rb scripts|word
which = ARGV[0] || "scripts"
re = which == "scripts" ? /\A[\p{Han}\p{Hiragana}\p{Katakana}\p{Thai}]\z/ :
                          /\A[\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\p{Join_Control}]\z/
ranges = []
start = nil
prev = nil
(0..0x10FFFF).each do |cp|
  next if cp >= 0xD800 && cp <= 0xDFFF
  hit = re.match?([cp].pack("U"))
  if hit
    if start && prev == cp - 1 then prev = cp else
      ranges << [start, prev] if start
      start = prev = cp
    end
  end
end
ranges << [start, prev] if start
puts "# Ruby #{RUBY_VERSION}, Unicode #{RbConfig::CONFIG['UNICODE_VERSION']}"
ranges.each { |a, b| printf("%X %X\n", a, b) }
