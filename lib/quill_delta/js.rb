# frozen_string_literal: true

module QuillDelta
  # Small helpers that give Ruby values JavaScript's semantics.
  #
  # quill-delta measures and cuts strings in UTF-16 code units, compares values
  # with lodash's isEqual and JavaScript's ===, and tests values for truthiness
  # the JavaScript way. These helpers do the same, so the results match
  # quill-delta exactly.
  #
  # Strings may hold lone UTF-16 surrogates (half an emoji, as JavaScript
  # allows). They are kept as their three WTF-8 bytes, so such a String is not
  # valid UTF-8; JSONText writes them back as \udxxx escapes.
  module JS
    # JavaScript's undefined: a property that is not there.
    class Undefined
      def inspect
        "undefined"
      end
      alias to_s inspect
    end

    UNDEFINED = Undefined.new.freeze

    UNITS = Encoding::UTF_32LE
    # A string "in units" is a UTF-32LE String with one character per UTF-16
    # code unit. Surrogates, which UTF-32 cannot hold, stand in as U+F0000 +
    # (unit - 0xD800); every character above U+FFFF is split first, so these
    # stand-ins cannot clash with real text.
    STAND_IN = 0xF0000
    HIGH_FIRST = STAND_IN
    HIGH_LAST = STAND_IN + 0x3FF
    LOW_FIRST = STAND_IN + 0x400
    LOW_LAST = STAND_IN + 0x7FF

    module_function

    # --- strings in UTF-16 code units -----------------------------------------

    # The UTF-16 code units of a String, as Integers.
    def code_units(str)
      return str.bytes if str.ascii_only?

      out = []
      str.unpack("U*").each do |cp|
        if cp > 0xFFFF
          cp -= 0x10000
          out << (0xD800 | (cp >> 10)) << (0xDC00 | (cp & 0x3FF))
        else
          out << cp
        end
      end
      out
    end

    # The string's length in UTF-16 code units, as JavaScript's length.
    def u16len(str)
      return str.bytesize if str.ascii_only?
      if str.valid_encoding?
        return str.match?(ASTRAL) ? str.length + str.scan(ASTRAL).size : str.length
      end

      cps = str.unpack("U*")
      cps.size + cps.count { |cp| cp > 0xFFFF }
    end

    ASTRAL = /[\u{10000}-\u{10FFFF}]/.freeze

    # The String "in units" (see UNITS): one character per UTF-16 code unit.
    def to_units(str)
      return str.encode(UNITS) if str.ascii_only?

      units = code_units(str).map! { |u| u.between?(0xD800, 0xDFFF) ? u - 0xD800 + STAND_IN : u }
      units.pack("V*").force_encoding(UNITS)
    end

    # A String "in units" back to UTF-8, joining surrogate pairs (lone ones stay).
    def from_units(units)
      from_code_units(units.unpack("V*").map! { |u| u >= STAND_IN ? u - STAND_IN + 0xD800 : u })
    end

    # UTF-16 code units (Integers) to a UTF-8 String; lone surrogates become WTF-8 bytes.
    def from_code_units(units)
      cps = []
      i = 0
      n = units.size
      while i < n
        u = units[i]
        if u.between?(0xD800, 0xDBFF) && i + 1 < n && units[i + 1].between?(0xDC00, 0xDFFF)
          cps << (0x10000 + ((u - 0xD800) << 10) + (units[i + 1] - 0xDC00))
          i += 2
        else
          cps << u
          i += 1
        end
      end
      cps.pack("U*").force_encoding(Encoding::UTF_8)
    end

    # A String in units from code units given as Integers or a plain String.
    def units(str)
      str.encoding == UNITS ? str : to_units(str)
    end

    # str.slice(start, end) with JavaScript's UTF-16 indexes (start >= 0).
    def u16slice(str, start, finish = nil)
      if str.ascii_only?
        finish = str.bytesize if finish.nil? || finish > str.bytesize
        return +"" if start >= finish

        return str.byteslice(start, finish - start).force_encoding(Encoding::UTF_8)
      end
      if str.valid_encoding? && !str.match?(ASTRAL)
        finish = str.length if finish.nil? || finish > str.length
        return +"" if start >= finish

        return str[start, finish - start]
      end
      u = to_units(str)
      finish = u.length if finish.nil? || finish > u.length
      return +"" if start >= finish

      from_units(u[start, finish - start])
    end

    # a + b, joining a high surrogate at the end of a with a low one at the start of b.
    def concat(a, b)
      if !a.empty? && !b.empty? && ends_with_high?(a) && starts_with_low?(b)
        return from_units(to_units(a) + to_units(b))
      end

      out = a.dup.force_encoding(Encoding::UTF_8)
      out << b.dup.force_encoding(Encoding::UTF_8)
      out
    end

    def ends_with_high?(str)
      n = str.bytesize
      n >= 3 && str.getbyte(n - 3) == 0xED && str.getbyte(n - 2).between?(0xA0, 0xAF)
    end

    def starts_with_low?(str)
      str.bytesize >= 3 && str.getbyte(0) == 0xED && str.getbyte(1).between?(0xB0, 0xBF)
    end

    # --- values -----------------------------------------------------------------

    # typeof x === "number"
    def number?(x)
      x.is_a?(Integer) || x.is_a?(Float)
    end

    # typeof x === "object" && x !== null
    def object?(x)
      x.is_a?(Hash) || x.is_a?(Array)
    end

    def typeof(x)
      case x
      when Undefined then "undefined"
      when nil, Hash, Array then "object"
      when true, false then "boolean"
      when Integer, Float then "number"
      when String, Symbol then "string"
      when Proc, Method then "function"
      else "object"
      end
    end

    # JavaScript truthiness: empty objects and arrays are true; 0, NaN and "" are false.
    def truthy(x)
      case x
      when nil, false, Undefined then false
      when Hash, Array, true then true
      when Float then !(x.nan? || x.zero?)
      when Integer then !x.zero?
      when String then !x.empty?
      else true
      end
    end

    # a === b: objects by identity, numbers by value, no type coercion.
    def strict_equal(a, b)
      return a.equal?(b) if object?(a) || object?(b)
      return a.equal?(b) if a.nil? || b.nil? || a.is_a?(Undefined) || b.is_a?(Undefined)
      return a.equal?(b) if a == true || a == false || b == true || b == false
      return a == b if number?(a) && number?(b)
      return a == b if a.is_a?(String) && b.is_a?(String)

      a.equal?(b)
    end

    # lodash's isEqual for JSON-like values (deep; key order does not matter).
    def deep_equal?(a, b)
      return true if a.equal?(b)

      case a
      when Hash
        return false unless b.is_a?(Hash) && a.size == b.size

        a.all? { |key, value| b.key?(key) && deep_equal?(value, b[key]) }
      when Array
        return false unless b.is_a?(Array) && a.size == b.size

        a.each_with_index.all? { |value, i| deep_equal?(value, b[i]) }
      else
        return false if object?(b)
        return a.equal?(b) if a == true || a == false || b == true || b == false
        return (a.nan? && b.nan?) || a == b if a.is_a?(Float) && b.is_a?(Float)
        return a == b if number?(a) && number?(b)
        return a == b if a.is_a?(String) && b.is_a?(String)

        false
      end
    end

    # lodash's cloneDeep for JSON-like values. Symbol keys and values become
    # Strings, so { bold: true } and { "bold" => true } are the same attributes.
    def clone(x)
      case x
      when Hash
        out = {}
        x.each { |k, v| out[k.is_a?(Symbol) ? k.to_s : k] = clone(v) }
        out
      when Array then x.map { |v| clone(v) }
      when Symbol then x.to_s
      else x
      end
    end

    # The value itself when it has no Symbol keys or values, else a copy with Strings.
    def normalize(x)
      symbols?(x) ? clone(x) : x
    end

    def symbols?(x)
      case x
      when Hash then x.any? { |k, v| k.is_a?(Symbol) || symbols?(v) }
      when Array then x.any? { |v| symbols?(v) }
      when Symbol then true
      else false
      end
    end

    # --- object keys ------------------------------------------------------------

    def index_key?(key)
      key.is_a?(String) && key.match?(/\A(?:0|[1-9][0-9]*)\z/) && key.to_i < 4_294_967_295
    end

    # Object.keys(h): integer-like keys first in numeric order, then the rest in order.
    def keys(hash)
      ks = hash.keys
      return ks unless ks.any? { |k| index_key?(k) }

      ints, rest = ks.partition { |k| index_key?(k) }
      ints.sort_by(&:to_i) + rest
    end

    # The Hash with its keys in JavaScript's order (the same Hash when already in it).
    def order(hash)
      ks = keys(hash)
      return hash if ks == hash.keys

      ks.to_h { |k| [k, hash[k]] }
    end
  end
end
