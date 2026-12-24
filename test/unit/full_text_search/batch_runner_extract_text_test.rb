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
end
