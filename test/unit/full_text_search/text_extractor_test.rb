require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class TextExtractorTest < ActiveSupport::TestCase
    def test_extractor_reused_within_same_thread
      assert_same(TextExtractor.extractor, TextExtractor.extractor)
    end

    def test_extractor_isolated_across_concurrent_threads
      ready = Queue.new
      start = Queue.new
      threads = Array.new(4) do
        Thread.new do
          ready.push(true)
          start.pop
          [TextExtractor.extractor, TextExtractor.extractor]
        end
      end
      4.times { ready.pop }
      4.times { start.push(true) }
      pairs = threads.collect(&:value)

      pairs.each do |first, second|
        assert_same(first, second)
      end
      assert_equal(4, pairs.collect { |first, _| first.object_id }.uniq.size)
    end
  end
end
