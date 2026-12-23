require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class AttachmentTest < ActiveSupport::TestCase
    include PrettyInspectable
    include NullValues

    def test_save
      filename = "testfile.txt"
      file = uploaded_test_file(filename, "text/plain")
      content = "this is a text file for upload tests\nwith multiple lines\n"
      attachment = Attachment.generate!(file: file)
      attachment.reload
      issue = attachment.container
      targets = Target.where(source_id: attachment.id,
                             source_type_id: Type.attachment.id)
      assert_equal([
                     {
                       "project_id" => issue.project_id,
                       "source_id" => attachment.id,
                       "source_type_id" => Type.attachment.id,
                       "last_modified_at" => attachment.created_on,
                       "registered_at" => attachment.created_on,
                       "title" => filename,
                       "is_private" => issue.is_private,
                       "is_container_private" => null_boolean,
                       "content" => [
                         attachment.description,
                         content,
                       ].compact.join("\n"),
                       "container_id" => issue.id,
                       "container_type_id" => Type.issue.id,
                       "custom_field_id" => null_number,
                       "tag_ids" => [
                         Tag.tracker(issue.tracker_id).id,
                         Tag.issue_status(issue.status_id).id,
                         Tag.user(issue.author_id).id,
                         Tag.extension("txt").id,
                       ],
                     }
                   ],
                   targets.collect {|target| target.attributes.except("id")})
    end

    def test_update_issue
      file = uploaded_test_file("testfile.txt", "text/plain")
      content = "this is a text file for upload tests\nwith multiple lines\n"
      attachment = Attachment.generate!(file: file)
      attachment.reload

      issue = attachment.container
      issue.assigned_to = User.find(3)
      issue.save!

      targets = Target.where(source_id: attachment.id,
                             source_type_id: Type.attachment.id)
      assert_equal([
                     [
                       Tag.tracker(issue.tracker_id),
                       Tag.issue_status(issue.status_id),
                       Tag.user(issue.author_id),
                       Tag.user(issue.assigned_to_id),
                       Tag.extension("txt"),
                     ].sort_by(&:id),
                   ],
                   targets.collect {|target| target.tags.sort_by(&:id)})
      assert_equal([content],
                   targets.collect {|target| target.content})
    end

    def test_destroy
      attachment = Attachment.generate!
      targets = Target.where(source_id: attachment.id,
                             source_type_id: Type.attachment.id)
      assert_equal(1, targets.size)
      attachment.destroy!
      assert_equal([], targets.reload.to_a)
    end
  end

  class AttachmentExtractTest < ActiveSupport::TestCase
    include PrettyInspectable

    def setup
      @server = nil
    end

    def setup_server
      path = "/extraction.json"
      logger = WEBrick::Log.new
      logger.level = logger.class::ERROR
      @server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1",
                                        Port: 0,
                                        Logger: logger,
                                        AccessLog: [])
      @server_url = "http://127.0.0.1:#{@server.config[:Port]}#{path}"
      @server.mount_proc(path) do |request, response|
        response.status = 200
        response.content_type = "application/json"
        response.body = JSON.generate(@server_response)
      end
      @server_thread = Thread.new do
        @server.start
      end
    end

    def teardown
      teardown_server
    end

    def teardown_server
      return if @server.nil?
      @server.shutdown
      @server_thread.join
    end

    def fixture_file_path(name)
      File.expand_path(File.join(File.dirname(__FILE__), "..", "..", "files", name))
    end

    def capture_log
      original_logger = Rails.logger
      begin
        logger = TestLogger.new
        Rails.logger = logger
        yield
        normalize_messages(logger.messages)
      ensure
        Rails.logger = original_logger
      end
    end

    def normalize_messages(messages)
      messages = messages.collect do |level, message|
        [level, message.lines(chomp: true).first]
      end
      messages = messages.find_all do |_level, message|
        message.start_with?("[full-text-search]")
      end
      messages.collect do |level, message|
        [
          level,
          message.gsub(/: (?:elapsed time|memory usage|memory usage diff): <.*?>/,
                       "")
        ]
      end
    end

    def format_log_message(message, context, error_message=nil)
      fts_target_id = context[:fts_target].id
      formatted_message = +"[full-text-search][text-extract] "
      formatted_message << "#{message}: "
      formatted_message << "FullTextSearch::Target: <#{fts_target_id}>: "
      formatted_message << "Attachment: <#{context[:attachment].id}>: "
      formatted_message << "path: <#{context[:path]}>: "
      formatted_message << "content-type: <#{context[:content_type]}>"
      formatted_message << ": #{error_message}" if error_message
      formatted_message
    end

    def test_encrypted
      filename = "encrypted.zip" # password is "password"
      content_type = "application/zip"
      file = fixture_file_upload(fixture_file_path(filename), content_type)
      attachment = nil
      messages = capture_log do
        attachment = Attachment.generate!(file: file)
      end
      path = attachment.filename
      context = {
        attachment: attachment,
        fts_target: attachment.to_fts_target,
        path: path,
        content_type: content_type,
      }
      error_message = "ChupaText::EncryptedError: " +
                      "Encrypted data: <file://#{attachment.diskfile}>(#{content_type})"
      assert_equal([
                     [
                       :error,
                       format_log_message("Failed to extract text",
                                          context,
                                          error_message),
                     ],
                   ],
                   messages)
    end

    def test_max_size
      filename = "japanese.txt"
      file = fixture_file_upload(fixture_file_path(filename), "text/plain")
      attachment = nil
      messages = capture_log do
        with_settings(plugin_full_text_search: {
                        "attachment_max_text_size_in_mb" => 7 / 1.megabytes.to_f,
                      }) do
          attachment = Attachment.generate!(file: file)
        end
      end
      target = attachment.to_fts_target
      context = {
        attachment: attachment,
        fts_target: target,
        path: attachment.filename,
        content_type: "text/plain",
      }
      assert_equal([
                     "こん",
                     [
                       [
                         :info,
                         format_log_message("Extracted",
                                            context),
                       ],
                     ],
                   ],
                   [
                     target.content,
                     messages,
                   ])
    end

    def test_excluded_extension
      filename = "japanese.txt"
      file = fixture_file_upload(fixture_file_path(filename), "text/plain")
      attachment = nil
      messages = capture_log do
        with_settings(plugin_full_text_search: {
                        "text_extraction_excluded_extensions" => "pdf, .txt",
                      }) do
          attachment = Attachment.generate!(file: file)
        end
      end
      target = attachment.to_fts_target
      context = {
        attachment: attachment,
        fts_target: target,
        path: attachment.filename,
        content_type: "text/plain",
      }
      assert_equal([
                     "",
                     [
                       [
                         :info,
                         format_log_message("Skipped by extension",
                                            context),
                       ],
                     ],
                   ],
                   [
                     target.content,
                     messages,
                   ])
    end

    def test_have_null
      filename = "have-null.txt"
      file = fixture_file_upload(fixture_file_path(filename), "text/plain")
      attachment = nil
      messages = capture_log do
        attachment = Attachment.generate!(file: file)
      end
      target = attachment.to_fts_target
      context = {
        attachment: attachment,
        fts_target: target,
        path: attachment.filename,
        content_type: "text/plain",
      }
      assert_equal([
                     "AB\n",
                     [
                       [
                         :info,
                         format_log_message("Extracted",
                                            context),
                       ],
                     ],
                   ],
                   [
                     target.content,
                     messages,
                   ])
    end

    def test_unreadable
      file = uploaded_test_file("testfile.txt", "text/plain")
      attachment = Attachment.generate!(file: file)
      FileUtils.rm(attachment.diskfile)
      mapper = AttachmentMapper.redmine_mapper(attachment)
      mapper.upsert_fts_target
      target = attachment.to_fts_target
      assert_equal([
                     "",
                     [Tag.text_extraction_error.id],
                   ],
                   [
                     target.content,
                     target.tag_ids & Tag.text_extraction_ids,
                   ])
    end

    def test_server_url
      setup_server
      filename = "one-page.pdf"
      @server_response = {
        "mime-type" => "appliation/pdf",
        "uri" => "file:///tmp/one-page.pdf",
        "path" => "/tmp/one-page.pdf",
        "size" => 100,
        "texts" => [
          {
            "mime-type" => "text/plain",
            "uri" => "file:///tmp/one-page.txt",
            "path" => "/tmp/one-page.txt",
            "size" => 8,
            "source-mime-types" => [
              "application/pdf",
            ],
            "body" => "one page",
          },
        ],
      }
      file = fixture_file_upload(fixture_file_path(filename), "application/pdf")
      with_settings(plugin_full_text_search: {
                      "server_url" => @server_url,
                    }) do
        attachment = Attachment.generate!(file: file)
        target = attachment.to_fts_target
        assert_equal("one page", target.content)
      end
    end
  end

  class AttachmentExtractRetryTest < ActiveSupport::TestCase
    def with_unavailable_server
      dummy_server_settings = {
        plugin_full_text_search: {
          # No server listens on this port.
          "server_url" => "http://127.0.0.1:229/extraction.json",
        }
      }
      with_settings(dummy_server_settings) do
        yield
      end
    end

    class WithInlineAdapterTest < self
      def test_extract_text_retryable
        with_unavailable_server do
          attachment = Attachment.generate!(file: mock_file)
          mapper = AttachmentMapper.redmine_mapper(attachment)
          assert_raise(ChupaText::HTTPServerNetworkError) do
            mapper.extract_text(retryable: true)
          end
        end
      end
    end

    class WithTestAdapterTest < self
      include ActiveJob::TestHelper

      def queue_adapter_for_test
        ActiveJob::QueueAdapters::TestAdapter.new
      end

      def test_immediate
        with_unavailable_server do
          attachment = Attachment.generate!(file: mock_file)
          mapper = AttachmentMapper.redmine_mapper(attachment)
          mapper.upsert_fts_target
          target = attachment.to_fts_target
          assert_enqueued_with(job: ExtractTextJob, args: [target.id])
          assert_equal([Tag.text_extraction_yet.id],
                       target.tag_ids & Tag.text_extraction_ids)
        end
      end

      def test_job
        with_unavailable_server do
          attachment = Attachment.generate!(file: mock_file)
          mapper = AttachmentMapper.redmine_mapper(attachment)
          mapper.upsert_fts_target
          target = attachment.to_fts_target
          assert_enqueued_with(job: ExtractTextJob, args: [target.id]) do
            ExtractTextJob.perform_now(target.id)
          end
          target.reload
          assert_equal([Tag.text_extraction_yet.id],
                       target.tag_ids & Tag.text_extraction_ids)
        end
      end

      def test_job_last_attempt
        with_unavailable_server do
          attachment = Attachment.generate!(file: mock_file)
          mapper = AttachmentMapper.redmine_mapper(attachment)
          mapper.upsert_fts_target
          target = attachment.to_fts_target
          job = ExtractTextJob.new(target.id)
          job.executions = ExtractTextJob::MAX_ATTEMPTS - 1
          assert_no_enqueued_jobs(only: ExtractTextJob) do
            job.perform_now
          end
          target.reload
          assert_equal([Tag.text_extraction_error.id],
                       target.tag_ids & Tag.text_extraction_ids)
        end
      end
    end
  end
end
