require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class TracerTest < ActiveSupport::TestCase
    def test_format_message_with_binary_error_message
      tracer = Tracer.new("[text-extract]")
      binary_msg = (+"invalid zip header: \x83\x65\x83\x58\x83\x67").force_encoding(Encoding::ASCII_8BIT)
      error = StandardError.new(binary_msg)
      error.set_backtrace(["/tmp/test.rb:1:in `unzip'"])

      formatted = tracer.send(:format_message,
                              "Failed to extract text",
                              [["path", "sample_日本語.zip"]],
                              error)
      assert_equal(Encoding::UTF_8, formatted.encoding)
      assert(formatted.valid_encoding?)
      assert_includes(formatted, "sample_日本語.zip")
      assert_includes(formatted, "StandardError: invalid zip header:")
    end

    def test_format_message_with_binary_data_value_and_nil_backtrace
      tracer = Tracer.new("[text-extract]")
      binary_path = (+"/trunk/\x93\xfa\x96\x7b.bin").force_encoding(Encoding::ASCII_8BIT)
      error = StandardError.new("plain ascii error")

      formatted = tracer.send(:format_message,
                              "Failed to extract text",
                              [["path", binary_path]],
                              error)
      assert_equal(Encoding::UTF_8, formatted.encoding)
      assert(formatted.valid_encoding?)
      assert_includes(formatted, "StandardError: plain ascii error")
    end
  end
end
