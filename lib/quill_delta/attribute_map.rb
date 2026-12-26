# frozen_string_literal: true

module QuillDelta
  # Formatting attributes on ops, such as { "bold" => true, "link" => "https://..." }:
  # the AttributeMap functions of quill-delta.
  #
  # The public functions treat nil as "no attributes" and return nil when
  # nothing is left. Symbol keys are accepted and come back as Strings.
  module AttributeMap
    UNDEFINED = JS::UNDEFINED

    class << self
      # The attributes of applying b on top of a. A key set to nil in b removes
      # it, unless keep_null is true (then the nil stays, as it does for a retain).
      def compose(a = nil, b = nil, keep_null = false)
        compose_js(as_js(a), as_js(b), keep_null)
      end

      # The attributes that turn a into b (nil for keys to remove), or nil if equal.
      def diff(a = nil, b = nil)
        diff_js(as_js(a), as_js(b))
      end

      # The attributes that undo applying attr to base.
      def invert(attr = nil, base = nil)
        invert_js(as_js(attr), as_js(base))
      end

      # b changed to apply after a. With priority, a wins where both set a key.
      def transform(a, b, priority = false)
        result = transform_js(as_js(a), as_js(b), priority)
        result.equal?(UNDEFINED) ? nil : result
      end

      # The functions below keep JavaScript's difference between a missing
      # value (UNDEFINED) and null (nil). Delta calls them this way.

      def compose_js(a = UNDEFINED, b = UNDEFINED, keep_null = false)
        a = {} if a.equal?(UNDEFINED) || !obj?(a)
        b = {} if b.equal?(UNDEFINED) || !obj?(b)
        attributes = JS.clone(b)
        unless keep_null
          source = attributes
          attributes = {}
          keys_of(source).each do |k|
            value = get(source, k)
            attributes[k] = value unless value.nil?
          end
        end
        if a.is_a?(Hash)
          JS.keys(a).each do |key|
            next unless !a[key].equal?(UNDEFINED) && get(b, key).equal?(UNDEFINED)
            raise TypeError, "Cannot set properties of null (setting '#{key}')" if attributes.nil?

            attributes = array_to_hash(attributes) if attributes.is_a?(Array)
            attributes[key] = a[key]
          end
        end
        unless attributes.is_a?(Hash)
          keys_of(attributes)
          return array_result(attributes)
        end
        result(attributes)
      end

      def diff_js(a = UNDEFINED, b = UNDEFINED)
        a = {} if a.equal?(UNDEFINED) || !obj?(a)
        b = {} if b.equal?(UNDEFINED) || !obj?(b)
        attributes = {}
        (keys_of(a) + keys_of(b)).each do |key|
          a_value = get(a, key)
          b_value = get(b, key)
          attributes[key] = b_value.equal?(UNDEFINED) ? nil : b_value unless JS.deep_equal?(a_value, b_value)
        end
        result(attributes)
      end

      def invert_js(attr = UNDEFINED, base = UNDEFINED)
        attr = {} if attr.equal?(UNDEFINED) || !JS.truthy(attr)
        base = {} if base.equal?(UNDEFINED)
        memo = {}
        keys_of(base).each do |key|
          base_value = get(base, key)
          attr_value = get(attr, key)
          memo[key] = base_value if !JS.strict_equal(base_value, attr_value) && !attr_value.equal?(UNDEFINED)
        end
        keys_of(attr).each do |key|
          attr_value = get(attr, key)
          base_value = get(base, key)
          memo[key] = nil if !JS.strict_equal(attr_value, base_value) && base_value.equal?(UNDEFINED)
        end
        JS.order(memo)
      end

      def transform_js(a, b, priority = false)
        return b unless obj?(a)
        return UNDEFINED unless obj?(b)
        return b unless priority

        attributes = {}
        keys_of(b).each do |key|
          attributes[key] = get(b, key) if get(a, key).equal?(UNDEFINED)
        end
        result(attributes)
      end

      private

      def as_js(value)
        value.nil? ? UNDEFINED : JS.normalize(value)
      end

      # typeof value === "object" (true for null too)
      def obj?(value)
        value.nil? || value.is_a?(Hash) || value.is_a?(Array)
      end

      def keys_of(value)
        raise TypeError, "Cannot convert undefined or null to object" if value.nil? || value.equal?(UNDEFINED)
        return JS.keys(value) if value.is_a?(Hash)
        return (0...value.size).map(&:to_s) if value.is_a?(Array)
        return (0...JS.u16len(value)).map(&:to_s) if value.is_a?(String)

        []
      end

      def get(obj, key)
        case obj
        when Hash then obj.fetch(key, UNDEFINED)
        when Array
          key.match?(/\A(?:0|[1-9][0-9]*)\z/) && key.to_i < obj.size ? obj[key.to_i] : UNDEFINED
        when nil
          raise TypeError, "Cannot read properties of null (reading '#{key}')"
        when JS::Undefined
          raise TypeError, "Cannot read properties of undefined (reading '#{key}')"
        when String
          key.match?(/\A(?:0|[1-9][0-9]*)\z/) && key.to_i < JS.u16len(obj) ? JS.u16slice(obj, key.to_i, key.to_i + 1) : UNDEFINED
        else UNDEFINED
        end
      end

      def array_to_hash(array)
        array.each_with_index.to_h { |v, i| [i.to_s, v] }
      end

      # An array b with keep_null: quill-delta returns the array itself when it has elements.
      def array_result(array)
        array.empty? ? nil : array
      end

      def result(attributes)
        attributes.empty? ? nil : JS.order(attributes)
      end
    end
  end
end
