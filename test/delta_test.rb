# frozen_string_literal: true

require "test_helper"
require "json"
require "support/compat"

# Behaviour of the gem on its own (no Node needed).
class DeltaTest < Minitest::Test
  include QuillDelta

  LONE_HIGH = [0xED, 0xA0, 0xBD].pack("C*").force_encoding(Encoding::UTF_8) # "\ud83d"
  LONE_LOW = [0xED, 0xB8, 0x80].pack("C*").force_encoding(Encoding::UTF_8)  # "\ude00"

  def test_build_merges_ops
    d = Delta.new.insert("Hello").insert(" world", nil).insert("!", { "bold" => true }).retain(0).delete(0)
    assert_equal [{ "insert" => "Hello world" }, { "insert" => "!", "attributes" => { "bold" => true } }], d.ops
    d = Delta.new.retain(2).retain(3).delete(1).delete(2)
    assert_equal [{ "retain" => 5 }, { "delete" => 3 }], d.ops
  end

  def test_symbol_keys_become_strings
    d = Delta.new.insert("a", bold: true, align: :center).insert({ image: "x.png" })
    assert_equal [{ "insert" => "a", "attributes" => { "bold" => true, "align" => "center" } },
                  { "insert" => { "image" => "x.png" } }], d.ops
    assert_equal d, Delta.new([{ insert: "a", attributes: { bold: true, align: "center" } },
                               { insert: { image: "x.png" } }])
    assert_equal [{ "insert" => "ab" }], Delta.new(ops: [{ insert: "a" }]).compose([{ retain: 1 }, { insert: "b" }]).ops
  end

  def test_insert_goes_before_delete
    assert_equal [{ "insert" => "x" }, { "delete" => 2 }], Delta.new.delete(2).insert("x").ops
    assert_equal [{ "insert" => "ab" }, { "delete" => 1 }], Delta.new.insert("a").delete(1).insert("b").ops
  end

  def test_push_copies_ops
    attributes = { "bold" => true }
    d = Delta.new.insert("a", attributes)
    attributes["bold"] = false
    assert_equal [{ "insert" => "a", "attributes" => { "bold" => true } }], d.ops
  end

  def test_constructor_shares_the_array
    ops = [{ "insert" => "a" }]
    d = Delta.new(ops)
    assert_same ops, d.ops
    assert_same ops, Delta.new({ "ops" => ops }).ops
    assert_same ops, Delta.new(d).ops
    assert_equal [], Delta.new.ops
  end

  def test_compose_readme_example
    doc = Delta.new.insert("Gandalf", bold: true).insert(" the ").insert("Grey", color: "#ccc")
    change = Delta.new.retain(12).delete(4).insert("White", color: "#fff")
    assert_equal [{ "insert" => "Gandalf", "attributes" => { "bold" => true } }, { "insert" => " the " },
                  { "insert" => "White", "attributes" => { "color" => "#fff" } }], doc.compose(change).ops
  end

  def test_compose_removes_null_attributes_on_inserts_only
    doc = Delta.new.insert("ab", bold: true, italic: true)
    assert_equal [{ "insert" => "ab", "attributes" => { "italic" => true } }],
                 doc.compose(Delta.new.retain(2, bold: nil)).ops
    change = Delta.new.retain(2, bold: true).compose(Delta.new.retain(2, bold: nil))
    assert_equal [{ "retain" => 2, "attributes" => { "bold" => nil } }], change.ops
  end

  def test_transform_convergence
    doc = Delta.new.insert("Hello\n")
    a = Delta.new.retain(5).insert(" there")
    b = Delta.new.retain(5).insert(" world").delete(1)
    a2 = b.transform(a, true)
    b2 = a.transform(b, false)
    assert_equal doc.compose(a).compose(b2), doc.compose(b).compose(a2)
  end

  def test_transform_position
    change = Delta.new.retain(5).insert("abc").delete(2)
    assert_equal 3, change.transform_position(3)
    assert_equal 8, change.transform_position(5)
    assert_equal 5, change.transform_position(5, true)
    assert_equal 8, change.transform_position(6)
    assert_equal 8, change.transform(6)
  end

  def test_diff_and_back
    a = Delta.new.insert("Hello world\n")
    b = Delta.new.insert("Hello ").insert("brave", bold: true).insert(" new world\n")
    change = a.diff(b)
    assert_equal [{ "retain" => 6 }, { "attributes" => { "bold" => true }, "insert" => "brave" },
                  { "insert" => " new " }], change.ops
    assert_equal b, a.compose(change)
    assert_equal [], a.diff(a).ops
    assert_equal [], a.diff(Delta.new(a.ops.dup)).ops
  end

  def test_diff_with_cursor_hint
    assert_equal [{ "delete" => 1 }], Delta.new.insert("xxx").diff(Delta.new.insert("xx"), 1).ops
    assert_equal [{ "retain" => 2 }, { "delete" => 1 }], Delta.new.insert("xxx").diff(Delta.new.insert("xx"), 3).ops
    cursor = { old_range: { index: 8, length: 0 }, new_range: { index: 18, length: 0 } }
    change = Delta.new.insert("hello world").diff(Delta.new.insert("hello wonderful world"), cursor)
    assert_equal [{ "retain" => 8 }, { "insert" => "nderful wo" }], change.ops
  end

  def test_diff_needs_documents
    error = assert_raises(Error) { Delta.new.retain(1).diff(Delta.new.insert("a")) }
    assert_equal "diff() called with non-document", error.message
    error = assert_raises(Error) { Delta.new.insert("a").diff(Delta.new.delete(1)) }
    assert_equal "diff() called on non-document", error.message
  end

  def test_invert_undoes
    base = Delta.new.insert("Hello", bold: true).insert(" world\n")
    change = Delta.new.retain(2).delete(3).insert("y").retain(3, italic: true, bold: nil)
    after = base.compose(change)
    assert_equal base, after.compose(change.invert(base))
  end

  def test_slice_counts_utf16_units
    d = Delta.new.insert("😀ab").insert({ "image" => "x.png" }).insert("cd")
    assert_equal 7, d.length
    assert_equal [{ "insert" => "ab" }, { "insert" => { "image" => "x.png" } }], d.slice(2, 5).ops
    # cutting through an emoji leaves half of it, as in JavaScript
    assert_equal [{ "insert" => LONE_LOW }], d.slice(1, 2).ops
    assert_equal '{"ops":[{"insert":"\\ude00"}]}', d.slice(1, 2).to_json
    assert_equal [{ "insert" => "😀" }], Delta.new.insert(LONE_HIGH).insert(LONE_LOW).ops
  end

  def test_change_length
    assert_equal(-1, Delta.new.retain(3).insert("ab").delete(4).insert({ "x" => 1 }).change_length)
  end

  def test_each_line
    doc = Delta.new.insert("Title").insert("\n", header: 1).insert("Item", bold: true)
               .insert("\n", list: "bullet").insert("tail")
    lines = []
    doc.each_line { |line, attributes, i| lines << [line.ops, attributes, i] }
    assert_equal [
      [[{ "insert" => "Title" }], { "header" => 1 }, 0],
      [[{ "insert" => "Item", "attributes" => { "bold" => true } }], { "list" => "bullet" }, 1],
      [[{ "insert" => "tail" }], {}, 2]
    ], lines
    seen = []
    doc.each_line do |_line, _attributes, i|
      seen << i
      next false
    end
    assert_equal [0], seen
    assert_equal 3, doc.each_line.count
  end

  def test_enumerable_helpers
    d = Delta.new.insert("a").insert({ "image" => "x" }).insert("b", bold: true)
    assert_equal [d.ops[0], d.ops[2]], d.filter { |op| op["insert"].is_a?(String) }
    assert_equal [1, 1, 1], d.map { |op| Op.length(op) }
    passed, failed = d.partition { |op| op.key?("attributes") }
    assert_equal [[d.ops[2]], d.ops[0, 2]], [passed, failed]
    assert_equal 3, d.reduce(0) { |n, op| n + Op.length(op) }
    seen = []
    d.for_each { |op| seen << op }
    assert_equal d.ops, seen
    assert_equal d.ops, d.to_a
  end

  def test_concat_merges_at_the_seam
    a = Delta.new.insert("a", bold: true)
    b = Delta.new.insert("b", bold: true).insert("c")
    assert_equal [{ "insert" => "ab", "attributes" => { "bold" => true } }, { "insert" => "c" }], a.concat(b).ops
    assert_equal [{ "insert" => "a", "attributes" => { "bold" => true } }], a.ops
  end

  def test_chop
    assert_equal [{ "insert" => "a" }], Delta.new.insert("a").retain(3).chop.ops
    assert_equal [{ "insert" => "a" }, { "retain" => 3, "attributes" => { "b" => true } }],
                 Delta.new.insert("a").retain(3, b: true).chop.ops
  end

  def test_op_iterator
    it = OpIterator.new([{ "insert" => "abc", "attributes" => { "b" => true } }, { "retain" => 2 }, { "delete" => 4 }])
    assert_equal ["insert", 3], [it.peek_type, it.peek_length]
    assert_equal({ "attributes" => { "b" => true }, "insert" => "ab" }, it.next(2))
    assert_equal [{ "attributes" => { "b" => true }, "insert" => "c" }, { "retain" => 2 }, { "delete" => 4 }], it.rest
    assert_equal({ "attributes" => { "b" => true }, "insert" => "c" }, it.next)
    assert_equal({ "retain" => 1 }, it.next(1))
    assert_equal({ "retain" => 1 }, it.next)
    assert_equal "delete", it.peek_type
    assert_equal({ "delete" => 4 }, it.next)
    refute it.has_next?
    assert_equal({ "retain" => Float::INFINITY }, it.next)
    assert_equal "retain", it.peek_type
  end

  def test_attribute_map
    assert_equal({ "italic" => true, "bold" => true },
                 AttributeMap.compose({ "bold" => true, "color" => "red" }, { "color" => nil, "italic" => true }))
    assert_equal({ "bold" => nil }, AttributeMap.compose({ bold: true }, { bold: nil }, true))
    assert_nil AttributeMap.compose(nil, nil)
    assert_equal({ "bold" => nil, "color" => "blue" },
                 AttributeMap.diff({ "bold" => true, "color" => "red" }, { "color" => "blue" }))
    assert_nil AttributeMap.diff({ "a" => 1 }, { "a" => 1 })
    assert_equal({ "color" => "red", "bold" => nil },
                 AttributeMap.invert({ "bold" => true, "color" => nil }, { "color" => "red" }))
    assert_equal({ "italic" => true }, AttributeMap.transform({ "bold" => true }, { "bold" => false, "italic" => true }, true))
    assert_equal({ "bold" => false }, AttributeMap.transform({ "bold" => true }, { "bold" => false }, false))
    assert_equal({ "bold" => false }, AttributeMap.transform(nil, { "bold" => false }, true))
  end

  def test_equality_is_strict_about_types
    # 1 and true are different in JavaScript, so these do not merge
    d = Delta.new.insert("a", x: 1).insert("b", x: true)
    assert_equal 2, d.ops.size
    refute_equal Delta.new.insert("a", x: 1), Delta.new.insert("a", x: true)
    assert_equal Delta.new.insert("a", x: 1), Delta.new.insert("a", x: 1.0)
  end

  def test_json_like_javascript
    d = Delta.new.insert("a\u2028😀#{LONE_HIGH}", "size" => 1.5, "n" => 2.0, "big" => 1e21, "10" => 1)
    text = d.to_json
    assert_equal "{\"ops\":[{\"insert\":\"a\u2028😀\\ud83d\",\"attributes\":{\"10\":1,\"size\":1.5,\"n\":2,\"big\":1e+21}}]}",
                 text
    assert_equal "a\u2028😀#{LONE_HIGH}".b, Delta.from_json(text).ops[0]["insert"].b
    assert_equal [{ "insert" => "x" }], Delta.from_json('[{"insert": "x"}]').ops
    assert_equal 1, JSON.parse(Delta.new.insert("a", "10" => 1).to_json)["ops"][0]["attributes"]["10"]
    assert_equal({ "ops" => [{ "insert" => "x" }] }, Delta.new.insert("x").to_h)
  end

  class TableEmbed
    def compose(a, b, _keep_null)
      QuillDelta::Delta.new(a).compose(QuillDelta::Delta.new(b)).ops
    end

    def invert(a, b)
      QuillDelta::Delta.new(a).invert(QuillDelta::Delta.new(b)).ops
    end

    def transform(a, b, priority)
      QuillDelta::Delta.new(a).transform(QuillDelta::Delta.new(b), priority).ops
    end
  end

  def test_embed_handlers
    Delta.register_embed(:table, TableEmbed.new)
    begin
      doc = Delta.new.insert({ "table" => [{ "insert" => "cell\n" }] })
      change = Delta.new.retain({ "table" => [{ "retain" => 4, "attributes" => { "bold" => true } }] })
      after = doc.compose(change)
      assert_equal [{ "insert" => { "table" => [{ "insert" => "cell", "attributes" => { "bold" => true } },
                                                { "insert" => "\n" }] } }], after.ops
      assert_equal doc, after.compose(change.invert(doc))
      other = Delta.new.retain({ "table" => [{ "insert" => "x" }] })
      assert_equal [{ "retain" => { "table" => [{ "insert" => "x" }] } }], change.transform(other, true).ops
    ensure
      Delta.unregister_embed("table")
    end
    error = assert_raises(Error) { Delta.new.insert({ "table" => [] }).compose(Delta.new.retain({ "table" => [] })) }
    assert_equal 'no handlers for embed type "table"', error.message
    error = assert_raises(Error) { Delta.new.insert("a").compose(Delta.new.retain({ "table" => [] })) }
    assert_equal "cannot retain a string", error.message
    error = assert_raises(Error) do
      Delta.new.insert({ "image" => "x" }).compose(Delta.new.retain({ "table" => [] }))
    end
    assert_equal "embed types not matched: image != table", error.message
  end

  def test_fast_diff
    assert_equal [[FastDiff::EQUAL, "Hello "], [FastDiff::INSERT, "there "], [FastDiff::EQUAL, "world"]],
                 FastDiff.diff("Hello world", "Hello there world", nil, true)
    assert_equal [[0, "ab"], [-1, "c😀"], [1, "😁"]], FastDiff.diff("abc😀", "ab😁")
    assert_equal [[-1, "x"], [0, "xx"]], FastDiff.diff("xxx", "xx", 1)
    assert_equal [[0, "xx"], [-1, "x"]], FastDiff.diff("xxx", "xx", 3)
    assert_equal [], FastDiff.diff("", "")
  end

  def test_diff_that_fast_diff_cannot_finish
    # quill-delta throws a RangeError here too: the text splits an emoji in half
    error = assert_raises(Error) do
      Delta.new.insert("😀").diff(Delta.new.insert("#{LONE_HIGH} #{LONE_LOW}"))
    end
    assert_includes error.message, "maximum recursion depth"
  end

  # Rules that hold for any document and changes.
  20.times do |seed|
    define_method("test_properties_seed_#{seed}") do
      gen = Compat::Gen.new(seed + 5000)
      r = Random.new(seed)
      40.times do
        doc = gen.document(0, [3, 10][r.rand(2)])
        a = gen.change(doc)
        b = gen.change(doc)
        begin
          after_a = doc.compose(a)
          after_b = doc.compose(b)
          # transform: both orders reach the same document
          left = after_a.compose(a.transform(b, true))
          right = after_b.compose(b.transform(a, false))
        rescue Error
          next # the generator makes some invalid changes on purpose
        end
        assert_equal left, right
        # invert undoes
        assert_equal doc, after_a.compose(a.invert(doc))
        # diff finds a change that gets there (unless a change split an emoji
        # in half, which quill-delta's diff cannot handle either)
        begin
          assert_equal after_a, doc.compose(doc.diff(after_a))
        rescue Error
          nil
        end
        # compose is associative
        c = gen.change(after_a)
        begin
          assert_equal doc.compose(a.compose(c)), doc.compose(a).compose(c)
        rescue Error
          nil
        end
        # lengths add up
        assert_equal doc.length + a.change_length, after_a.length
      end
    end
  end
end
