require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class BatchRunnerExtractTextTest < ActiveSupport::TestCase
    def test_ids
      file = uploaded_test_file("testfile.txt", "text/plain")
      attachment = Attachment.generate!(file: file)
      target = attachment.to_fts_target
      target.update!(content: "")
      runner = BatchRunner.new
      runner.extract_text(ids: [target.id])
      target.reload
      assert_equal("this is a text file for upload tests\n" +
                   "with multiple lines\n",
                   target.content)
    end
  end

  class BatchRunnerExtractTextRetryTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def queue_adapter_for_test
      ActiveJob::QueueAdapters::TestAdapter.new
    end

    def test_unavailable_server
      dummy_server_settings = {
        plugin_full_text_search: {
          # No server listens on this port.
          "server_url" => "http://127.0.0.1:229/extraction.json",
        }
      }
      with_settings(dummy_server_settings) do
        attachment = Attachment.generate!(file: mock_file)
        mapper = AttachmentMapper.redmine_mapper(attachment)
        mapper.upsert_fts_target(extract_text: :later)
        target = attachment.to_fts_target
        runner = BatchRunner.new
        assert_enqueued_with(job: ExtractTextJob, args: [target.id]) do
          runner.extract_text(ids: [target.id])
        end
        target.reload
        assert_equal([Tag.text_extraction_yet.id],
                     target.tag_ids & Tag.text_extraction_ids)
      end
    end
  end
end
