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

    def test_project
      targets = Project.where(id: [1, 2]).order(:id).collect do |project|
        file = uploaded_test_file("testfile.txt", "text/plain")
        issue = Issue.generate!(project: project)
        attachment = Attachment.generate!(file: file, container: issue)
        target = attachment.to_fts_target
        target.update!(content: "")
        target
      end
      runner = BatchRunner.new
      runner.extract_text(project: Project.find(1))
      assert_equal([
                     "this is a text file for upload tests\n" +
                     "with multiple lines\n",
                     "",
                   ],
                   targets.collect {|target| target.reload.content})
    end

    def test_change
      project = Project.find(3)
      url = self.class.repository_path("git")
      repository = Repository::Git.create(project: project, url: url)
      repository.fetch_changesets
      target = Target.where(source_type_id: Type.change.id)
                 .where.not(content: "")
                 .first
      content = target.content
      target.update!(content: "")
      runner = BatchRunner.new
      runner.extract_text(ids: [target.id])
      target.reload
      assert_equal(content, target.content)
    end

    def test_deleted_source
      file = uploaded_test_file("testfile.txt", "text/plain")
      attachment = Attachment.generate!(file: file)
      target = attachment.to_fts_target
      # `delete_all` doesn't call `after_destroy`.
      # So the record of `fts_targets` isn't removed.
      Attachment.where(id: attachment.id).delete_all
      runner = BatchRunner.new
      assert_nothing_raised do
        runner.extract_text(ids: [target.id])
      end
    end

    def test_yet_only
      targets = 2.times.collect do
        file = uploaded_test_file("testfile.txt", "text/plain")
        attachment = Attachment.generate!(file: file)
        target = attachment.to_fts_target
        target.update!(content: "")
        target
      end
      yet_tag_id = Tag.text_extraction_yet.id
      targets[0].update!(tag_ids: targets[0].tag_ids + [yet_tag_id])
      runner = BatchRunner.new
      runner.extract_text(yet_only: true)
      assert_equal([
                     "this is a text file for upload tests\n" +
                     "with multiple lines\n",
                     "",
                   ],
                   targets.collect {|target| target.reload.content})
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
