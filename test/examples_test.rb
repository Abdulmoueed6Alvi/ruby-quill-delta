# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

class ExamplesTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_collab_server_example
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", File.join(ROOT, "lib"),
                                      File.join(ROOT, "examples", "collab_server.rb"))
    assert status.success?, err
    assert_includes out, 'lines: ["Hello there world!"]'
  end
end
