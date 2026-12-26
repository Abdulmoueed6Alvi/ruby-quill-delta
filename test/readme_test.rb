# frozen_string_literal: true

require "test_helper"

# The examples in README.md give these results.
class ReadmeTest < Minitest::Test
  Delta = QuillDelta::Delta

  def test_quick_start
    doc = Delta.new.insert("Gandalf", bold: true).insert(" the ").insert("Grey", color: "#ccc")
    change = Delta.new.retain(12).delete(4).insert("White", color: "#fff")
    assert_equal '{"ops":[{"attributes":{"bold":true},"insert":"Gandalf"},{"insert":" the "},' \
                 '{"attributes":{"color":"#fff"},"insert":"White"}]}', doc.compose(change).to_json
  end

  def test_several_people_typing
    doc = Delta.new.insert("Hello world\n")
    first = Delta.new.retain(5).insert(" there")
    second = Delta.new.retain(11).insert("!", bold: true)
    second_after = first.transform(second, true)
    assert_equal [{ "retain" => 17 }, { "insert" => "!", "attributes" => { "bold" => true } }], second_after.ops
    doc = doc.compose(first).compose(second_after)
    assert_equal "Hello there world!\n", doc.map { |op| op["insert"] }.join
    assert_equal 17, first.transform_position(11)
  end

  def test_diff_undo_and_lines
    old = Delta.new.insert("Hello world\n")
    new = Delta.new.insert("Hello ").insert("brave", bold: true).insert(" new world\n")
    change = old.diff(new)
    assert_equal [{ "retain" => 6 }, { "attributes" => { "bold" => true }, "insert" => "brave" },
                  { "insert" => " new " }], change.ops
    undo = change.invert(old)
    assert_equal old, old.compose(change).compose(undo)
  end

  def test_rails_style_params
    params = { "delta" => { "ops" => [{ "retain" => 5 }, { "insert" => "!" }] } }
    stored = Delta.from_json('{"ops":[{"insert":"Hello\n"}]}')
    assert_equal '{"ops":[{"insert":"Hello!\n"}]}', stored.compose(Delta.new(params["delta"])).to_json
  end
end
