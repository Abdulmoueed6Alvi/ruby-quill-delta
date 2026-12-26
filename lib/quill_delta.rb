# frozen_string_literal: true

require_relative "quill_delta/version"

# Quill's Delta format for Ruby: compose, transform, diff and invert rich text
# changes from Quill editors with the same results as quill-delta 5.1.0.
module QuillDelta
  # Raised where quill-delta throws an Error (a non-document in diff, an
  # unknown embed type and so on).
  class Error < StandardError; end
end

require_relative "quill_delta/js"
require_relative "quill_delta/json_text"
require_relative "quill_delta/fast_diff"
require_relative "quill_delta/attribute_map"
require_relative "quill_delta/op_iterator"
require_relative "quill_delta/delta"
