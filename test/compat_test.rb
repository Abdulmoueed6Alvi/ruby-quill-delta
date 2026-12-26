# frozen_string_literal: true

require "test_helper"
require "support/compat"

# This gem against quill-delta 5.1.0 itself, run in Node (test/js). Skipped
# without node and `npm install` in test/js, unless QUILLDELTA_REQUIRE_JS=1.
class CompatTest < Minitest::Test
  # QUILLDELTA_SEEDS: comma-separated seeds or ranges, such as "1-50" (default 1-3).
  def self.seeds
    ENV.fetch("QUILLDELTA_SEEDS", "1-3").split(",").flat_map do |part|
      first, last = part.strip.split("-", 2)
      (first.to_i..(last || first).to_i).to_a
    end
  end

  CALLS = Integer(ENV.fetch("QUILLDELTA_CALLS", "300"))
  HANDPICKED = File.read(File.join(__dir__, "fixtures", "handpicked.jsonl"), encoding: "UTF-8")
                   .split("\n").reject(&:empty?)

  def setup
    skip "needs node and `npm install` in test/js" unless Compat.node
  end

  def check(lines)
    js = Compat.run_js(lines)
    rb = Compat.run_ruby(lines)
    assert_equal js.size, rb.size
    bad = lines.each_index.reject { |i| Compat.same?(rb[i], js[i]) }
    return if bad.empty?

    i = bad.first
    flunk "#{bad.size} of #{lines.size} calls differ from quill-delta; first:\ncall #{lines[i]}\nrb   #{rb[i]}\njs   #{js[i]}"
  end

  def test_handpicked_calls_match_quill_delta
    check(HANDPICKED)
  end

  seeds.each do |seed|
    define_method("test_random_calls_match_quill_delta_seed_#{seed}") do
      check(Compat::Gen.new(seed).calls(CALLS).map { |c| Compat.dump(c) })
    end
  end
end
