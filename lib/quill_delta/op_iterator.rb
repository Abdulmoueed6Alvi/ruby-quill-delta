# frozen_string_literal: true

module QuillDelta
  # One operation is a Hash: { "insert" => ... }, { "retain" => ... } or
  # { "delete" => n }, maybe with "attributes". Lengths count UTF-16 code
  # units, as in JavaScript: "😀" has length 2.
  module Op
    # The length of an op: characters inserted, retained or deleted; 1 for an embed.
    def self.length(op)
      delete = op["delete"]
      return delete if JS.number?(delete)

      retain = op["retain"]
      return retain if JS.number?(retain)
      return 1 if JS.object?(retain)

      insert = op["insert"]
      insert.is_a?(String) ? JS.u16len(insert) : 1
    end
  end

  # Walks a list of ops, handing out pieces of a given length.
  class OpIterator
    INFINITY = Float::INFINITY

    attr_accessor :ops, :index, :offset

    def initialize(ops)
      @ops = ops
      @index = 0
      @offset = 0
    end

    def has_next? # rubocop:disable Naming/PredicateName
      peek_length < INFINITY
    end

    # The next op, or the next length units of it.
    def next(length = nil)
      length = INFINITY if length.nil? || length == 0 || (length.is_a?(Float) && length.nan?) # rubocop:disable Style/NumericPredicate
      return { "retain" => INFINITY } unless @index < @ops.size

      next_op = @ops[@index]
      offset = @offset
      op_length = Op.length(next_op)
      if length >= op_length - offset
        length = op_length - offset
        @index += 1
        @offset = 0
      else
        @offset += length
      end
      return { "delete" => length } if JS.number?(next_op["delete"])

      ret_op = {}
      attributes = next_op.fetch("attributes", JS::UNDEFINED)
      ret_op["attributes"] = attributes if JS.truthy(attributes)
      retain = next_op["retain"]
      if JS.number?(retain)
        ret_op["retain"] = length
      elsif JS.object?(retain)
        ret_op["retain"] = retain
      else
        insert = next_op.fetch("insert", JS::UNDEFINED)
        ret_op["insert"] = insert.is_a?(String) ? JS.u16slice(insert, offset.to_i, (offset + length).to_i) : insert
      end
      ret_op
    end

    def peek
      @index < @ops.size ? @ops[@index] : nil
    end

    def peek_length
      @index < @ops.size ? Op.length(@ops[@index]) - @offset : INFINITY
    end

    def peek_type
      return "retain" unless @index < @ops.size

      op = @ops[@index]
      return "delete" if JS.number?(op["delete"])

      retain = op["retain"]
      return "retain" if JS.number?(retain) || JS.object?(retain)

      "insert"
    end

    def rest
      return [] unless has_next?
      return @ops[@index..] if @offset.zero?

      offset = @offset
      index = @index
      next_op = self.next
      rest = @ops[@index..]
      @offset = offset
      @index = index
      [next_op, *rest]
    end
  end
end
