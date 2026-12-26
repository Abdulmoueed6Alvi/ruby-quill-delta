# frozen_string_literal: true

module QuillDelta
  # A rich text document or a change to one, as a list of ops.
  #
  # Works like quill-delta's Delta: build one with #insert, #retain and
  # #delete, then #compose, #transform, #diff or #invert it. The ops are plain
  # Hashes and Arrays with String keys, so a delta goes to and from JSON
  # unchanged, and the results are the same as quill-delta 5.1.0's (lengths
  # count UTF-16 code units, like JavaScript's).
  #
  # Delta.new(ops) takes an Array of ops, a Hash with an "ops" (or :ops)
  # Array, such as parsed JSON, or another Delta. Like quill-delta, it uses
  # that Array itself rather than a copy (unless it has Symbol keys, which
  # are turned into Strings).
  class Delta
    include Enumerable

    NULL_CHARACTER = "\u0000".encode(JS::UNITS).freeze # stands for an embed in #diff
    UNDEFINED = JS::UNDEFINED
    INFINITY = Float::INFINITY

    @handlers = {}

    class << self
      attr_reader :handlers

      # Registers how to compose, invert and transform embeds of one type, so
      # embeds of that type can be retained (changed), as Quill does for
      # tables. The handler responds to compose(a, b, keep_null),
      # invert(a, b) and transform(a, b, priority).
      def register_embed(embed_type, handler)
        Delta.handlers[embed_type.to_s] = handler
      end

      def unregister_embed(embed_type)
        Delta.handlers.delete(embed_type.to_s)
      end

      def get_handler(embed_type) # rubocop:disable Naming/AccessorMethodName
        handler = Delta.handlers[embed_type]
        raise Error, %(no handlers for embed type "#{embed_type}") unless handler

        handler
      end

      # A Delta from JSON text: {"ops": [...]} or a bare list of ops. Lone
      # UTF-16 surrogates ("\ud83d") are kept, as JavaScript keeps them.
      def from_json(text)
        new(JSONText.parse(text))
      end

      # The ops of a Delta, an Array or a Hash with "ops".
      def ops_of(value)
        case value
        when Delta then value.ops
        when Array then JS.normalize(value)
        when Hash
          ops = value.key?("ops") ? value["ops"] : value[:ops]
          ops.is_a?(Array) ? JS.normalize(ops) : []
        else
          value.respond_to?(:ops) && value.ops.is_a?(Array) ? value.ops : []
        end
      end
    end

    attr_accessor :ops

    def initialize(ops = nil)
      @ops = ops.nil? ? [] : Delta.ops_of(ops)
    end

    # --- building --------------------------------------------------------------

    # Inserts text (a String) or an embed (a Hash such as { "image" => url }).
    def insert(arg, attributes = nil)
      return self if arg.is_a?(String) && arg.empty?

      new_op = { "insert" => arg }
      new_op["attributes"] = attributes if attributes.is_a?(Hash) && !attributes.empty?
      push(new_op)
    end

    # Deletes length characters.
    def delete(length)
      return self if length <= 0

      push({ "delete" => length })
    end

    # Keeps length characters, optionally changing their attributes (nil
    # removes one). length can also be an embed change such as { "table" => ops }.
    def retain(length, attributes = nil)
      return self if JS.number?(length) && length <= 0

      new_op = { "retain" => length }
      new_op["attributes"] = attributes if attributes.is_a?(Hash) && !attributes.empty?
      push(new_op)
    end

    # Adds an op at the end, merging it with the last op where possible.
    def push(new_op)
      index = @ops.size
      last_op = index.positive? ? @ops[index - 1] : nil
      new_op = JS.clone(new_op)
      if last_op.is_a?(Hash)
        if JS.number?(new_op["delete"]) && JS.number?(last_op["delete"])
          @ops[index - 1] = { "delete" => last_op["delete"] + new_op["delete"] }
          return self
        end
        # It does not matter whether we insert before or after deleting at the
        # same index, so always insert first.
        if JS.number?(last_op["delete"]) && !new_op["insert"].nil?
          index -= 1
          last_op = index.positive? ? @ops[index - 1] : nil
          unless last_op.is_a?(Hash)
            @ops.unshift(new_op)
            return self
          end
        end
        if JS.deep_equal?(attrs(new_op), attrs(last_op))
          new_insert = new_op["insert"]
          last_insert = last_op["insert"]
          if new_insert.is_a?(String) && last_insert.is_a?(String)
            merged = { "insert" => JS.concat(last_insert, new_insert) }
            merged["attributes"] = new_op["attributes"] if object_attributes?(new_op)
            @ops[index - 1] = merged
            return self
          end
          new_retain = new_op["retain"]
          last_retain = last_op["retain"]
          if JS.number?(new_retain) && JS.number?(last_retain)
            merged = { "retain" => last_retain + new_retain }
            merged["attributes"] = new_op["attributes"] if object_attributes?(new_op)
            @ops[index - 1] = merged
            return self
          end
        end
      end
      if index == @ops.size
        @ops.push(new_op)
      else
        @ops.insert(index, new_op)
      end
      self
    end

    # Removes a plain retain at the end (it changes nothing).
    def chop
      last_op = @ops.last
      @ops.pop if last_op && JS.number?(last_op["retain"]) && !JS.truthy(attrs(last_op))
      self
    end

    # --- list helpers ------------------------------------------------------------

    # Yields each op. Enumerable adds map, filter, partition, reduce and the rest.
    def each(&block)
      return enum_for(:each) unless block

      @ops.each(&block)
      self
    end

    alias for_each each

    # How much the document's length changes: inserted minus deleted.
    def change_length
      @ops.reduce(0) do |length, elem|
        if JS.truthy(elem["insert"])
          length + Op.length(elem)
        elsif JS.truthy(elem["delete"])
          length - elem["delete"]
        else
          length
        end
      end
    end

    # The total length of all ops.
    def length
      @ops.reduce(0) { |length, elem| length + Op.length(elem) }
    end

    # The ops between two positions.
    def slice(start = 0, finish = INFINITY)
      ops = []
      iter = OpIterator.new(@ops)
      index = 0
      while index < finish && iter.has_next?
        if index < start
          next_op = iter.next(start - index)
        else
          next_op = iter.next(finish - index)
          ops.push(next_op)
        end
        index += Op.length(next_op)
      end
      Delta.wrap(ops)
    end

    # --- operations ----------------------------------------------------------------

    # This change followed by other, as one change.
    def compose(other)
      other_ops = Delta.ops_of(other)
      this_iter = OpIterator.new(@ops)
      other_iter = OpIterator.new(other_ops)
      ops = []
      first_other = other_iter.peek
      if !first_other.nil? && JS.number?(first_other["retain"]) && first_other["attributes"].nil?
        first_left = first_other["retain"]
        while this_iter.peek_type == "insert" && this_iter.peek_length <= first_left
          first_left -= this_iter.peek_length
          ops.push(this_iter.next)
        end
        other_iter.next(first_other["retain"] - first_left) if first_other["retain"] - first_left > 0
      end
      delta = Delta.wrap(ops)
      while this_iter.has_next? || other_iter.has_next?
        if other_iter.peek_type == "insert"
          delta.push(other_iter.next)
        elsif this_iter.peek_type == "delete"
          delta.push(this_iter.next)
        else
          length = [this_iter.peek_length, other_iter.peek_length].min
          this_op = this_iter.next(length)
          other_op = other_iter.next(length)
          other_retain = other_op.fetch("retain", UNDEFINED)
          if JS.truthy(other_retain)
            new_op = {}
            this_retain = this_op.fetch("retain", UNDEFINED)
            if JS.number?(this_retain)
              new_op["retain"] = JS.number?(other_retain) ? length : other_retain
            elsif JS.number?(other_retain)
              if missing?(this_retain)
                new_op["insert"] = this_op.fetch("insert", UNDEFINED)
              else
                new_op["retain"] = this_retain
              end
            else
              action = missing?(this_retain) ? "insert" : "retain"
              embed_type, this_data, other_data = Delta.embed_type_and_data(this_op.fetch(action, UNDEFINED),
                                                                            other_retain)
              handler = Delta.get_handler(embed_type)
              new_op[action] = { embed_type => handler.compose(this_data, other_data, action == "retain") }
            end
            # Keep null when composing with a retain, drop it for inserts.
            attributes = AttributeMap.compose_js(attrs(this_op), attrs(other_op), JS.number?(this_retain))
            new_op["attributes"] = attributes if attributes
            delta.push(new_op)
            # Shortcut when the rest of other is just retain.
            if !other_iter.has_next? && JS.deep_equal?(delta.ops.last, new_op)
              rest = Delta.wrap(this_iter.rest)
              return delta.concat(rest).chop
            end
          # Other op should be a delete; we could be an insert or a retain.
          # An insert followed by a delete cancels out.
          elsif JS.number?(other_op["delete"]) &&
                (JS.number?(this_op["retain"]) || JS.object?(this_op["retain"]))
            delta.push(other_op)
          end
        end
      end
      delta.chop
    end

    # This delta's ops followed by other's.
    def concat(other)
      other_ops = Delta.ops_of(other)
      delta = Delta.wrap(@ops.dup)
      unless other_ops.empty?
        delta.push(other_ops[0])
        delta.ops = delta.ops + other_ops[1..]
      end
      delta
    end

    # The change that turns this document into other (both must be inserts only).
    #
    # cursor is an optional hint for the text diff, as in quill-delta: the
    # cursor index in this document, or { "oldRange" => { "index", "length" },
    # "newRange" => { "index", "length" } } for the selection before and after.
    def diff(other, cursor = nil)
      other_ops = Delta.ops_of(other)
      return Delta.new if @ops.equal?(other_ops)

      strings = [text_of(@ops, "with"), text_of(other_ops, "on")]
      ret_delta = Delta.new
      begin
        diff_result = FastDiff.diff_units(strings[0], strings[1], cursor, true)
      rescue SystemStackError
        # fast-diff recurses without end on some texts that split a surrogate
        # pair (half an emoji); quill-delta throws a RangeError.
        raise Error, "diff() failed: maximum recursion depth exceeded"
      end
      this_iter = OpIterator.new(@ops)
      other_iter = OpIterator.new(other_ops)
      diff_result.each do |kind, text|
        length = text.length
        while length.positive?
          op_length = 0
          case kind
          when FastDiff::INSERT
            op_length = [other_iter.peek_length, length].min
            ret_delta.push(other_iter.next(op_length))
          when FastDiff::DELETE
            op_length = [length, this_iter.peek_length].min
            this_iter.next(op_length)
            ret_delta.delete(op_length)
          when FastDiff::EQUAL
            op_length = [this_iter.peek_length, other_iter.peek_length, length].min
            this_op = this_iter.next(op_length)
            other_op = other_iter.next(op_length)
            if JS.deep_equal?(this_op.fetch("insert", UNDEFINED), other_op.fetch("insert", UNDEFINED))
              ret_delta.retain(op_length, AttributeMap.diff_js(attrs(this_op), attrs(other_op)))
            else
              ret_delta.push(other_op).delete(op_length)
            end
          end
          length -= op_length
        end
      end
      ret_delta.chop
    end

    # Yields (line, attributes, index) for each line of a document: line is a
    # Delta, attributes are the line's own (block) attributes, from its
    # newline. Return false from the block (next false) to stop.
    def each_line(newline = "\n")
      return enum_for(:each_line, newline) unless block_given?

      iter = OpIterator.new(@ops)
      line = Delta.new
      i = 0
      unit_newline = JS.to_units(newline)
      while iter.has_next?
        return if iter.peek_type != "insert"

        this_op = iter.peek
        start = Op.length(this_op) - iter.peek_length
        insert = this_op["insert"]
        index =
          if insert.is_a?(String)
            found = start <= JS.u16len(insert) ? JS.to_units(insert).index(unit_newline, start) : nil
            found.nil? ? -1 : found - start
          else
            -1
          end
        if index.negative?
          line.push(iter.next)
        elsif index.positive?
          line.push(iter.next(index))
        else
          attributes = iter.next(1)["attributes"]
          return if yield(line, JS.truthy(attributes) ? attributes : {}, i) == false

          i += 1
          line = Delta.new
        end
      end
      yield(line, {}, i) if line.length.positive?
      nil
    end

    # The change that undoes this one, given the document it was applied to.
    def invert(base)
      base_delta = base.is_a?(Delta) ? base : Delta.new(base)
      inverted = Delta.new
      base_index = 0
      @ops.each do |op|
        retain = op.fetch("retain", UNDEFINED)
        if JS.truthy(op["insert"])
          inverted.delete(Op.length(op))
        elsif JS.number?(retain) && op["attributes"].nil?
          inverted.retain(retain)
          base_index += retain
        elsif JS.truthy(op["delete"]) || JS.number?(retain)
          length = JS.truthy(op["delete"]) ? op["delete"] : retain
          base_delta.slice(base_index, base_index + length).ops.each do |base_op|
            if JS.truthy(op["delete"])
              inverted.push(base_op)
            elsif JS.truthy(retain) && JS.truthy(op["attributes"])
              inverted.retain(Op.length(base_op), AttributeMap.invert_js(attrs(op), attrs(base_op)))
            end
          end
          base_index += length
        elsif JS.object?(retain)
          sliced = base_delta.slice(base_index, base_index + 1)
          base_op = OpIterator.new(sliced.ops).next
          embed_type, op_data, base_op_data = Delta.embed_type_and_data(retain, base_op.fetch("insert", UNDEFINED))
          handler = Delta.get_handler(embed_type)
          inverted.retain({ embed_type => handler.invert(op_data, base_op_data) },
                          AttributeMap.invert_js(attrs(op), attrs(base_op)))
          base_index += 1
        end
      end
      inverted.chop
    end

    # Changes other (a Delta, or a position) to apply after this delta.
    #
    # Both deltas were made against the same document. With priority, this
    # delta is taken to have happened first, so its inserts come first and
    # its attributes win.
    def transform(other, priority = false)
      priority = priority ? true : false
      return transform_position(other, priority) if JS.number?(other)

      this_iter = OpIterator.new(@ops)
      other_iter = OpIterator.new(Delta.ops_of(other))
      delta = Delta.new
      while this_iter.has_next? || other_iter.has_next?
        if this_iter.peek_type == "insert" && (priority || other_iter.peek_type != "insert")
          delta.retain(Op.length(this_iter.next))
        elsif other_iter.peek_type == "insert"
          delta.push(other_iter.next)
        else
          length = [this_iter.peek_length, other_iter.peek_length].min
          this_op = this_iter.next(length)
          other_op = other_iter.next(length)
          # Our delete makes their delete redundant or removes their retain.
          next if JS.truthy(this_op["delete"])

          if JS.truthy(other_op["delete"])
            delta.push(other_op)
          else
            this_data = this_op.fetch("retain", UNDEFINED)
            other_data = other_op.fetch("retain", UNDEFINED)
            transformed = JS.object?(other_data) ? other_data : length
            if JS.object?(this_data) && JS.object?(other_data)
              embed_type = Delta.first_key(this_data)
              if embed_type == Delta.first_key(other_data)
                handler = Delta.get_handler(embed_type)
                transformed = {
                  embed_type => handler.transform(Delta.embed_value(this_data, embed_type),
                                                  Delta.embed_value(other_data, embed_type), priority)
                }
              end
            end
            # We retain either their retain or insert.
            attributes = AttributeMap.transform_js(attrs(this_op), attrs(other_op), priority)
            delta.retain(transformed, attributes.is_a?(Hash) ? attributes : nil)
          end
        end
      end
      delta.chop
    end

    # Where position index ends up after this change.
    def transform_position(index, priority = false)
      iter = OpIterator.new(@ops)
      offset = 0
      while iter.has_next? && offset <= index
        length = iter.peek_length
        next_type = iter.peek_type
        iter.next
        if next_type == "delete"
          index -= [length, index - offset].min
          next
        end
        index += length if next_type == "insert" && (offset < index || !priority)
        offset += length
      end
      index
    end

    # --- Ruby conveniences --------------------------------------------------------

    # { "ops" => [...] }, what JSON.stringify(delta) writes.
    def to_h
      { "ops" => @ops }
    end

    # JSON text, exactly as JSON.stringify(delta) writes it in JavaScript.
    def to_json(*_args)
      JSONText.generate(to_h)
    end

    def ==(other)
      other.is_a?(Delta) && JS.deep_equal?(@ops, other.ops)
    end

    def inspect
      "#<QuillDelta::Delta #{@ops.inspect}>"
    end
    alias to_s inspect

    # --- internals ----------------------------------------------------------------

    class << self
      # A Delta on ops built here (no Symbol check).
      def wrap(ops)
        delta = allocate
        delta.ops = ops
        delta
      end

      def first_key(value)
        keys = if value.is_a?(Hash) then JS.keys(value)
               elsif value.is_a?(Array) then (0...value.size).map(&:to_s)
               else []
               end
        keys.empty? ? UNDEFINED : keys[0]
      end

      def embed_value(value, key)
        return value.fetch(key, UNDEFINED) if value.is_a?(Hash)
        return value[key.to_i] if value.is_a?(Array) && key.is_a?(String) && key.match?(/\A\d+\z/) &&
                                  key.to_i < value.size

        UNDEFINED
      end

      def embed_type_and_data(a, b)
        raise Error, "cannot retain a #{JS.typeof(a)}" unless JS.object?(a)
        raise Error, "cannot retain a #{JS.typeof(b)}" unless JS.object?(b)

        embed_type = first_key(a)
        if !JS.truthy(embed_type) || embed_type != first_key(b)
          raise Error, "embed types not matched: #{embed_type} != #{first_key(b)}"
        end

        [embed_type, embed_value(a, embed_type), embed_value(b, embed_type)]
      end
    end

    private

    def attrs(op)
      op.fetch("attributes", UNDEFINED)
    end

    def missing?(value)
      value.nil? || value.equal?(UNDEFINED)
    end

    def object_attributes?(op)
      op.key?("attributes") && (op["attributes"].nil? || JS.object?(op["attributes"]))
    end

    def text_of(ops, prep)
      parts = ops.map do |op|
        insert = op["insert"]
        raise Error, "diff() called #{prep} non-document" if insert.nil?

        insert.is_a?(String) ? JS.to_units(insert) : NULL_CHARACTER
      end
      parts.empty? ? FastDiff::EMPTY : parts.join.force_encoding(JS::UNITS)
    end
  end
end
