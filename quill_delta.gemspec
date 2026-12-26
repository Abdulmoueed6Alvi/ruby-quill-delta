# frozen_string_literal: true

require_relative "lib/quill_delta/version"

Gem::Specification.new do |spec|
  spec.name = "quill_delta"
  spec.version = QuillDelta::VERSION
  spec.authors = ["Abdul Moueed Alvi"]
  spec.summary = "Quill's Delta format for Ruby: compose, transform, diff and invert rich text changes, " \
                 "with the same results as quill-delta 5.1.0."
  spec.description = "A Ruby port of quill-delta, the library Quill editors use for documents and changes. " \
                     "Rails and other Ruby backends can apply the changes Quill sends, merge changes from " \
                     "people typing at once (operational transformation), keep undo history and diff two " \
                     "versions. Results match quill-delta 5.1.0 byte for byte, including its text diff " \
                     "and UTF-16 lengths. Pure Ruby, no dependencies."
  spec.homepage = "https://github.com/Abdulmoueed6Alvi/ruby-quill-delta"
  spec.licenses = ["MIT", "BSD-3-Clause", "Apache-2.0"]
  spec.required_ruby_version = ">= 3.0"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE NOTICE LICENSE-APACHE CHANGELOG.md]
  spec.require_paths = ["lib"]
end
