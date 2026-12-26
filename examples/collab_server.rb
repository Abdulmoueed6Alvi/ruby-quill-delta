# frozen_string_literal: true

# A small collaborative editing server, the way Quill apps usually build one
# (in Rails this would sit behind an ActionCable channel).
#
# Every Quill editor sends its changes as deltas, each made against the
# version of the document the editor had. The server transforms a late change
# over the changes that got in first, applies it, and sends the transformed
# change to the other editors. Run it to see two editors typing at once end
# up with the same text:
#
#   ruby -Ilib examples/collab_server.rb

require "quill_delta"

# The document on the server and the changes that made it.
class Document
  attr_reader :content, :history

  def initialize(content = QuillDelta::Delta.new.insert("\n"))
    @content = content
    @history = [] # change i turned version i into i + 1
  end

  def version
    @history.size
  end

  # Applies a change made against base_version; returns it as applied and the new version.
  def submit(change, base_version)
    @history[base_version..].each do |applied|
      # applied got here first, so it has priority
      change = applied.transform(change, true)
    end
    @content = @content.compose(change)
    @history << change
    [change, version]
  end
end

# One person's editor.
class Editor
  attr_reader :name, :content, :pending
  attr_accessor :version

  def initialize(name, content, version)
    @name = name
    @content = content
    @version = version
    @pending = []
  end

  def type(change)
    @content = @content.compose(change)
    @pending << change
  end

  # A change from someone else that the server applied before ours.
  def receive(change, version)
    # Move the incoming change past our own changes the server has not seen
    # yet, and move ours past it, so both sides line up.
    @pending.each_index do |i|
      mine = @pending[i]
      change, @pending[i] = mine.transform(change, false), change.transform(mine, true)
    end
    @content = @content.compose(change)
    @version = version
  end
end

server = Document.new(QuillDelta::Delta.new.insert("Hello world\n"))
ada = Editor.new("Ada", server.content, server.version)
bob = Editor.new("Bob", server.content, server.version)

# Both type at the same time, against version 0.
ada.type(QuillDelta::Delta.new.retain(5).insert(" there"))
bob.type(QuillDelta::Delta.new.retain(11).insert("!", bold: true))

# Ada's change reaches the server first.
applied, version = server.submit(ada.pending.shift, ada.version)
ada.version = version
bob.receive(applied, version)

# Then Bob's. Bob has already moved it past Ada's change, so he sends it
# against version 1. (A change sent against version 0 would work too: the
# server transforms it over everything newer than its base version.)
applied, version = server.submit(bob.pending.shift, bob.version)
bob.version = version
ada.receive(applied, version)

[ada, bob].each { |who| puts "#{who.name.ljust(4)} sees #{who.content.to_json}" }
puts "server has #{server.content.to_json}"
raise "editors disagree" unless ada.content == bob.content && bob.content == server.content

lines = []
server.content.each_line do |line, _attributes, _index|
  lines << line.map { |op| op["insert"] }.grep(String).join
end
puts "lines: #{lines.inspect}"
