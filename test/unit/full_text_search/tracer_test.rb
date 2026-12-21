require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class TracerTest < ActiveSupport::TestCase
    def trace(data, error)
      output = StringIO.new
      original_logger = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(output)
      begin
        tracer = Tracer.new("[test]")
        tracer.trace(:error, "TestLabel", data, error: error)
      ensure
        Rails.logger = original_logger
      end
      output.string
    end

    def test_binary_error_message
      error = StandardError.new("壊れたファイル".b)
      error.set_backtrace(["empty.rb:1", "broken.rb:2"])
      message = trace([["path", "日本語.zip"]], error)
      assert_equal([
                     "[full-text-search][test] TestLabel: path: <日本語.zip>",
                     ": StandardError: 壊れたファイル\nempty.rb:1\nbroken.rb:2\n",
                   ],
                   [
                     message[/\A.*?(?=: elapsed time:)/],
                     message[/: StandardError:.*\z/m],
                   ])
    end

    def test_invalid_byte
      error = StandardError.new("invalid: \xff".b)
      error.set_backtrace([])
      message = trace([["path", "日本語\xff.zip".b]], error)
      assert_equal([
                     "[full-text-search][test] TestLabel: path: <日本語\uFFFD.zip>",
                     ": StandardError: invalid: \uFFFD\n\n",
                   ],
                   [
                     message[/\A.*?(?=: elapsed time:)/],
                     message[/: StandardError:.*\z/m],
                   ])
    end

    def test_non_utf8_error_message
      error = StandardError.new("しふとじすファイル".encode("Shift_JIS"))
      error.set_backtrace([])
      message = trace([["path", "日本語.zip"]], error)
      assert_equal([
                     "[full-text-search][test] TestLabel: path: <日本語.zip>",
                     ": StandardError: しふとじすファイル\n\n",
                   ],
                   [
                     message[/\A.*?(?=: elapsed time:)/],
                     message[/: StandardError:.*\z/m],
                   ])
    end
  end
end
