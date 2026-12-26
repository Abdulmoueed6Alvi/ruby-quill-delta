# frozen_string_literal: true

# Runs the same calls through quill-delta 5.1.0 in Node (test/js/compat.mjs)
# and through this gem, and compares the JSON results byte for byte.

require "open3"
require "quill_delta"

module Compat
  JS_DIR = File.expand_path("../js", __dir__)
  UNDEFINED = QuillDelta::JS::UNDEFINED
  Delta = QuillDelta::Delta

  # The same handler as compat.mjs: embed data is itself a list of ops.
  class DeltaEmbed
    def compose(a, b, _keep_null)
      Delta.new(a).compose(Delta.new(b)).ops
    end

    def invert(a, b)
      Delta.new(a).invert(Delta.new(b)).ops
    end

    def transform(a, b, priority)
      Delta.new(a).transform(Delta.new(b), priority).ops
    end
  end

  Delta.register_embed("delta", DeltaEmbed.new)

  ATTR = {
    "compose" => :compose_js, "diff" => :diff_js, "invert" => :invert_js, "transform" => :transform_js
  }.freeze

  module_function

  def node
    path = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "node") }
              .find { |f| File.executable?(f) }
    return path if path && File.directory?(File.join(JS_DIR, "node_modules", "quill-delta"))
    raise "node and test/js/node_modules are needed: cd test/js && npm install" if ENV["QUILLDELTA_REQUIRE_JS"] == "1"

    nil
  end

  def dump(value)
    QuillDelta::JSONText.generate(value)
  end

  def run_js(lines)
    out, err, status = Open3.capture3(node, File.join(JS_DIR, "compat.mjs"), stdin_data: "#{lines.join("\n")}\n",
                                                                               binmode: true)
    raise "compat.mjs failed: #{err}" unless status.success?

    out.force_encoding(Encoding::UTF_8).split("\n")
  end

  def run_ruby(lines)
    lines.map { |line| run_line(line) }
  end

  def run_line(line)
    call = QuillDelta::JSONText.parse(line)
    dump({ "ok" => run_one(call) })
  rescue QuillDelta::Error => e
    if e.message.include?("maximum recursion depth")
      dump({ "error" => "RangeError", "message" => "Maximum call stack size exceeded" })
    else
      dump({ "error" => "Error", "message" => e.message })
    end
  rescue SystemStackError
    dump({ "error" => "RangeError", "message" => "Maximum call stack size exceeded" })
  rescue TypeError => e
    dump({ "error" => "TypeError", "message" => e.message })
  end

  def build(calls)
    delta = Delta.new
    calls.each { |method, *args| delta.public_send(method, *args) }
    delta
  end

  def run_one(call)
    d = ->(x) { Delta.new(x) }
    a = call["a"]
    b = call["b"]
    case call["op"]
    when "build" then build(call["calls"])
    when "compose" then d[a].compose(d[b])
    when "transform" then d[a].transform(d[b], call["priority"])
    when "transformPosition" then d[a].transform_position(call["index"], call["priority"])
    when "diff" then d[a].diff(d[b], call["cursor"])
    when "invert" then d[a].invert(d[b])
    when "slice" then d[a].slice(call["start"], call.key?("end") ? call["end"] : Float::INFINITY)
    when "concat" then d[a].concat(d[b])
    when "length" then { "length" => d[a].length, "changeLength" => d[a].change_length }
    when "chop" then d[a].chop
    when "eachLine"
      lines = []
      stop = call["stop"]
      d[a].each_line(call.fetch("newline", "\n")) do |line, attributes, i|
        lines << [line, attributes, i]
        next false if !stop.nil? && i >= stop
      end
      lines
    when "attr"
      args = call["args"].map { |x| x == "__undefined__" ? UNDEFINED : x }
      result = QuillDelta::AttributeMap.public_send(ATTR.fetch(call["fn"]), *args)
      { "r" => result.nil? || result.equal?(UNDEFINED) ? "undefined" : result }
    when "fastDiff"
      QuillDelta::FastDiff.diff(call["a"], call["b"], call["cursor"], call.fetch("cleanup", false))
    when "roundtrip"
      doc = d[a]
      change = d[b]
      after = doc.compose(change)
      inverted = change.invert(doc)
      { "after" => after, "inverted" => inverted, "back" => after.compose(inverted), "diff" => doc.diff(after) }
    else raise ArgumentError, "unknown op #{call['op']}"
    end
  end

  def same?(rb, js)
    return true if rb == js

    # TypeError messages are V8's own wording; only the kind has to match.
    r = QuillDelta::JSONText.parse(rb)
    j = QuillDelta::JSONText.parse(js)
    r["error"] == "TypeError" && j["error"] == "TypeError"
  end

  # Random documents and changes.
  class Gen
    WORDS = ["a", "b", "ab", "the", "cat", " ", "  ", "\n", "\n\n", "é", "😀", "x😀y", "中文", "hello world", "\t",
             ".", "Ab"].freeze
    ATTR_KEYS = %w[bold italic color link header align list].freeze

    def initialize(seed)
      @r = Random.new(seed)
    end

    def rand_int(low, high)
      @r.rand(low..high)
    end

    def choice(list)
      list[@r.rand(list.size)]
    end

    def text(max_words = 6)
      Array.new(rand_int(1, max_words)) { choice(WORDS) }.join
    end

    def value(allow_null)
      x = @r.rand
      return nil if allow_null && x < 0.2
      return true if x < 0.45
      return choice(["red", "blue", "https://a.example", ""]) if x < 0.65
      return choice([1, 2, 3, 0]) if x < 0.8
      return false if x < 0.9

      { "v" => choice([1, 2]) }
    end

    def attrs(allow_null = false, prob = 0.4)
      return nil if @r.rand > prob

      ATTR_KEYS.sample(rand_int(1, 3), random: @r).to_h { |k| [k, value(allow_null)] }
    end

    def embed(depth = 0)
      return { "delta" => document(depth + 1, 3).ops } if depth < 1 && @r.rand < 0.4

      { "image" => choice(["a.png", "b.png"]) }
    end

    def document(depth = 0, max_ops = 6)
      d = Delta.new
      rand_int(0, max_ops).times do
        if @r.rand < 0.12
          d.insert(embed(depth), attrs)
        else
          d.insert(text, attrs)
        end
      end
      d.insert("\n", attrs) if @r.rand < 0.8
      d
    end

    # A change that fits doc (mostly), built from the doc's own ops.
    def change(doc, depth = 0)
      ops = []
      doc.ops.each do |op|
        length = Delta.new([op]).length
        pos = 0
        while pos < length
          n = rand_int(1, [1, (length - pos).to_i].max)
          kind = @r.rand
          if kind < 0.18
            ops << insert_op
            next
          end
          if kind < 0.45
            ops << { "delete" => n }
          elsif kind < 0.65 && op["insert"].is_a?(Hash) && op["insert"].key?("delta") && depth < 1
            inner = Delta.new(op["insert"]["delta"])
            retain = { "retain" => { "delta" => change(inner, depth + 1).ops } }
            a = attrs(true)
            retain["attributes"] = a if a
            ops << retain
            n = 1
          elsif kind >= 0.65 && kind < 0.655
            # sometimes wrong on purpose: an embed retain on text
            ops << { "retain" => { "delta" => [{ "insert" => "z" }] } }
            n = 1
          else
            retain = { "retain" => n }
            a = attrs(true)
            retain["attributes"] = a if a
            ops << retain
          end
          pos += n
        end
      end
      ops << insert_op if @r.rand < 0.3
      ops << { "retain" => rand_int(1, 5) } if @r.rand < 0.1
      d = Delta.new
      ops.each { |op| d.push(op) }
      d
    end

    def apply(doc, change)
      doc.compose(change)
    rescue QuillDelta::Error
      doc
    end

    def insert_op
      op = { "insert" => @r.rand < 0.1 ? embed : text(3) }
      a = attrs
      op["attributes"] = a if a
      op
    end

    def cursor(a, b)
      x = @r.rand
      n = QuillDelta::JS.u16len(a)
      return nil if x < 0.5
      return rand_int(-1, n + 1) if x < 0.75

      old_len = choice([0, 0, 1, 2])
      _ = b
      {
        "oldRange" => { "index" => rand_int(0, n), "length" => old_len },
        "newRange" => { "index" => rand_int(0, n + 2), "length" => choice([0, 0, 1]) }
      }
    end

    def plain(doc)
      doc.ops.map { |op| op["insert"].is_a?(String) ? op["insert"] : "\0" }.join
    end

    def calls(count)
      out = []
      count.times do
        # Now and then a longer document, so the text diff takes its slower paths.
        doc = @r.rand < 0.15 ? document(0, 30) : document
        x = @r.rand
        if x < 0.2
          out << { "op" => "compose", "a" => doc.ops, "b" => change(doc).ops }
          c1 = change(doc)
          out << { "op" => "compose", "a" => c1.ops, "b" => change(apply(doc, c1)).ops }
        elsif x < 0.38
          a = change(doc)
          b = change(doc)
          out << { "op" => "transform", "a" => a.ops, "b" => b.ops, "priority" => @r.rand < 0.5 }
          out << { "op" => "transformPosition", "a" => a.ops, "index" => rand_int(0, doc.length.to_i + 2),
                   "priority" => @r.rand < 0.5 }
        elsif x < 0.56
          other = @r.rand < 0.3 ? document : apply(doc, change(doc))
          other = document if other.ops.any? { |op| !op["insert"].is_a?(String) && !op["insert"].is_a?(Hash) }
          call = { "op" => "diff", "a" => doc.ops, "b" => other.ops }
          c = cursor(plain(doc), plain(other))
          call["cursor"] = c unless c.nil?
          out << call
        elsif x < 0.7
          out << { "op" => "roundtrip", "a" => doc.ops, "b" => change(doc).ops }
          out << { "op" => "invert", "a" => change(doc).ops, "b" => doc.ops }
        elsif x < 0.76
          n = doc.length.to_i
          call = { "op" => "slice", "a" => doc.ops, "start" => rand_int(0, n + 1) }
          call["end"] = rand_int(0, n + 2) if @r.rand < 0.7
          out << call
          out << { "op" => "concat", "a" => change(doc).ops, "b" => change(doc).ops }
        elsif x < 0.82
          call = { "op" => "eachLine", "a" => doc.ops }
          call["stop"] = rand_int(0, 3) if @r.rand < 0.3
          call["newline"] = choice(["a", " ", "\n\n", "😀"]) if @r.rand < 0.2
          out << call
          out << { "op" => "length", "a" => change(doc).ops }
          out << { "op" => "chop", "a" => change(doc).ops }
        elsif x < 0.88
          calls = []
          rand_int(1, 8).times do
            m = @r.rand
            if m < 0.4
              a = attrs(true)
              calls << ["insert", text(2), *([a] if a)]
            elsif m < 0.5
              calls << ["insert", embed]
            elsif m < 0.75
              a = attrs(true)
              calls << ["retain", rand_int(-1, 4), *([a] if a)]
            elsif m < 0.8
              calls << ["retain", { "delta" => [{ "insert" => "q" }] }]
            else
              calls << ["delete", rand_int(-1, 4)]
            end
          end
          out << { "op" => "build", "calls" => calls }
        elsif x < 0.94
          fn = choice(%w[compose diff invert transform])
          args = [attr_arg, attr_arg]
          # (JavaScript would read String.prototype methods such as "link" off a string)
          args = args.map { |a| a == "str" ? {} : a } if fn == "invert"
          args << (@r.rand < 0.5) if %w[compose transform].include?(fn)
          out << { "op" => "attr", "fn" => fn, "args" => args }
        else
          size = @r.rand < 0.3 ? 40 : 8
          ta = text(size)
          tb = text(size)
          if @r.rand < 0.5
            rand_int(1, 4).times do
              i, j = [rand_int(0, tb.length), rand_int(0, tb.length)].sort
              tb = tb[0, i] + text(2) + tb[j..]
            end
            tb = ta[0, ta.length / 3] + tb + ta[(ta.length / 3)..] if @r.rand < 0.3
          end
          call = { "op" => "fastDiff", "a" => ta, "b" => tb, "cleanup" => @r.rand < 0.6 }
          c = cursor(ta, tb)
          call["cursor"] = c unless c.nil?
          out << call
        end
      end
      out
    end

    def attr_arg
      x = @r.rand
      return nil if x < 0.08
      return "__undefined__" if x < 0.15
      return "str" if x < 0.2

      attrs(true, 1.0) || {}
    end
  end
end
