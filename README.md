# quill_delta

[![CI](https://github.com/Abdulmoueed6Alvi/ruby-quill-delta/actions/workflows/ci.yml/badge.svg)](https://github.com/Abdulmoueed6Alvi/ruby-quill-delta/actions/workflows/ci.yml)

[Quill](https://quilljs.com)'s Delta format for Ruby. Compose, transform, diff and invert the rich text
changes that Quill editors send, with the same results as
[quill-delta](https://github.com/slab/delta) 5.1.0, the library Quill 2 uses in the browser.

Typical use: a Rails (or Sinatra, Hanami, Roda) backend for a Quill editor that has to apply changes to
the stored document, merge changes from several people typing at once, keep an undo history or find what
changed between two versions.

```ruby
require "quill_delta"

doc = QuillDelta::Delta.new.insert("Gandalf", bold: true).insert(" the ").insert("Grey", color: "#ccc")
change = QuillDelta::Delta.new.retain(12).delete(4).insert("White", color: "#fff")

doc = doc.compose(change)
doc.to_json
# {"ops":[{"attributes":{"bold":true},"insert":"Gandalf"},{"insert":" the "},
#         {"attributes":{"color":"#fff"},"insert":"White"}]}
```

- Behaves like **quill-delta 5.1.0**, including its text diff (a port of fast-diff 1.3.0). The test suite
  runs every case through quill-delta itself in Node and through this gem, and the JSON results must be
  the same byte for byte. Before the first release, about 200,000 random calls matched.
- Lengths and positions count UTF-16 code units, as JavaScript does, so an index from the browser
  (a cursor, a selection, a `retain`) means the same here. `"😀"` has length 2.
- Ops are plain Hashes and Arrays with String keys: `QuillDelta::Delta.new(JSON.parse(body))` reads what
  Quill sends, and `delta.to_json` writes what `JSON.stringify(delta)` writes. Symbol keys work too when
  you build deltas in Ruby (`insert("x", bold: true)`); they are stored as Strings.
- No dependencies. Ruby 3.0+.

Before this gem, RubyGems had Quill gems for the editor's assets and for turning deltas into HTML, but
nothing that composes or transforms deltas.

## Install

```sh
gem install quill_delta
```

or in a Gemfile: `gem "quill_delta"`.

## Working with changes from Quill

In the browser, Quill gives you each change as a Delta:

```js
quill.on("text-change", (delta) => {
  fetch("/docs/1/changes", { method: "POST", body: JSON.stringify({ version, delta }) });
});
```

On the server, apply it to the stored document:

```ruby
class ChangesController < ApplicationController
  def create
    document = Document.find(params[:document_id])
    stored = QuillDelta::Delta.from_json(document.content)   # {"ops": [...]}
    change = QuillDelta::Delta.new(params.require(:delta).to_unsafe_h)
    document.update!(content: stored.compose(change).to_json)
  end
end
```

`Delta.new` takes an Array of ops, a Hash with `"ops"` (or `:ops`), or another Delta.

### Several people typing at once

Two changes made against the same version are merged with `transform`. The change that reached the
server first gets `priority` true:

```ruby
doc = QuillDelta::Delta.new.insert("Hello world\n")
first = QuillDelta::Delta.new.retain(5).insert(" there")               # reached the server first
second = QuillDelta::Delta.new.retain(11).insert("!", bold: true)      # made against the same version

second_after = first.transform(second, true)          # [{"retain"=>17}, {"insert"=>"!", ...}]
doc = doc.compose(first).compose(second_after)         # "Hello there world!\n"

first.transform_position(11)                            # 17: where a cursor at 11 moves to
```

[examples/collab_server.rb](examples/collab_server.rb) is a small server and two editors that type at
the same time and end up with the same document (in Rails it would sit behind an ActionCable channel).

### Diff, undo and lines

```ruby
old = QuillDelta::Delta.new.insert("Hello world\n")
new = QuillDelta::Delta.new.insert("Hello ").insert("brave", bold: true).insert(" new world\n")

change = old.diff(new)        # [{"retain"=>6}, {"attributes"=>{"bold"=>true}, "insert"=>"brave"}, {"insert"=>" new "}]
undo = change.invert(old)     # old.compose(change).compose(undo) == old

new.each_line { |line, attributes, index| puts "#{index}: #{line.ops} #{attributes}" }
```

`each_line` yields each line's own attributes (Quill keeps block formats such as headers and lists on the
newline), which helps when you turn a document into HTML, Markdown or plain text. Return `false` from
the block (`next false`) to stop early. `diff` takes the cursor hint that quill-delta takes too: an index,
or `{ "oldRange" => { "index" => 8, "length" => 0 }, "newRange" => { "index" => 18, "length" => 0 } }`.

### Embeds

Images, videos and other embeds are Hashes: `insert({ "image" => "https://..." })`. To change an embed's
data with `retain` (as Quill does for tables), register a handler for its type:

```ruby
class TableHandler
  def compose(a, b, keep_null)
    QuillDelta::Delta.new(a).compose(QuillDelta::Delta.new(b)).ops
  end

  def invert(a, b)
    QuillDelta::Delta.new(a).invert(QuillDelta::Delta.new(b)).ops
  end

  def transform(a, b, priority)
    QuillDelta::Delta.new(a).transform(QuillDelta::Delta.new(b), priority).ops
  end
end

QuillDelta::Delta.register_embed("table", TableHandler.new)
```

## API

Everything quill-delta has, with Ruby names:

| quill-delta | quill_delta |
| --- | --- |
| `new Delta(ops)` | `QuillDelta::Delta.new(ops)` |
| `insert`, `delete`, `retain`, `push`, `chop` | the same |
| `compose`, `transform`, `transformPosition`, `diff`, `invert` | `compose`, `transform`, `transform_position`, `diff`, `invert` |
| `slice`, `concat`, `eachLine`, `length`, `changeLength` | `slice`, `concat`, `each_line`, `length`, `change_length` |
| `filter`, `forEach`, `map`, `partition`, `reduce` | from `Enumerable` over the ops (`for_each` is `each`) |
| `Delta.registerEmbed`, `unregisterEmbed`, `getHandler` | `register_embed`, `unregister_embed`, `get_handler` |
| `AttributeMap.compose/diff/invert/transform` | `QuillDelta::AttributeMap.compose/diff/invert/transform` |
| `Op.length`, `OpIterator` | `QuillDelta::Op.length`, `QuillDelta::OpIterator` (`has_next?`, `next`, `peek`, `peek_length`, `peek_type`, `rest`) |

Ruby extras: `Delta.from_json`, `to_json`, `to_h`, `==` (deep equality, as lodash's `isEqual`) and
`QuillDelta::FastDiff.diff(a, b, cursor, cleanup)`, the text diff on its own.

Where quill-delta throws an `Error` (a non-document in `diff`, an embed type with no handler, and so on),
this gem raises `QuillDelta::Error` with the same message. As in JavaScript, `1` and `true` are different
values, while `1` and `1.0` are the same.

When a delta cuts an emoji in half (JavaScript strings allow that), the half is kept as its WTF-8 bytes,
so the String is not valid UTF-8. `to_json` writes it back as `\ud83d`, the way JavaScript does, and
`Delta.from_json` reads such text. Ruby's own `JSON.generate` refuses these strings, so use `to_json`.

One thing to know from quill-delta itself: its text diff never finishes on some documents where a change
put text between the two halves of an emoji (in JavaScript it ends with a `RangeError`). Here `diff`
raises `QuillDelta::Error` in the same cases. Quill itself never splits an emoji, so this only happens
with hand-made deltas.

## How it is tested against quill-delta

`test/compat_test.rb` sends the same calls to quill-delta 5.1.0 in Node (`test/js/compat.mjs`) and to
this gem, and compares the JSON results as text: hand-picked cases, then random documents and changes
with text, emoji, attributes (with nulls), image embeds and embeds that hold their own Delta. Every
function is covered: compose, transform, transformPosition, diff with and without a cursor, invert,
slice, concat, eachLine, the builders, AttributeMap and fast-diff. Errors must match too.

```sh
bundle install
cd test/js && npm install && cd ../..
bundle exec rake test
QUILLDELTA_SEEDS=1-100 bundle exec rake test    # more random calls (300 per seed)
```

Without Node the comparison tests are skipped and the rest still run.

## Speed

Pure Ruby, so slower than quill-delta on V8. On the machine the tests ran on (Ruby 3.3), for a document
of about 6,000 characters in 340 ops: composing a small change takes about 2 ms (quill-delta: 0.1 ms),
diffing two versions about 9 ms (0.4 ms), and transforming two small changes about 25 µs (6 µs). Diffing
two completely different texts of that size is the slow case: about 1.5 s (0.13 s).

## License

MIT. The code ported from quill-delta keeps its BSD 3-Clause license (Copyright 2022, Slab, Inc.), and the
port of fast-diff keeps its Apache 2.0 license (from Google's diff-match-patch). See [NOTICE](NOTICE).

This gem is not made by or affiliated with Slab or the Quill project.
