require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class UpdateIssueContentJobTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def queue_adapter_for_test
      ActiveJob::QueueAdapters::TestAdapter.new
    end

    def with_save_raising(error_class, fail_times: 1)
      attempts = 0
      original_method = IssueContent.method(:find_or_initialize_by)
      original_save = IssueContent.instance_method(:save!)
      IssueContent.define_singleton_method(:find_or_initialize_by) do |*args, **kwargs|
        content = original_method.call(*args, **kwargs)
        content.define_singleton_method(:save!) do |*save_args, **save_kwargs, &save_block|
          attempts += 1
          raise error_class.new("transient race") if attempts <= fail_times
          original_save.bind_call(self, *save_args, **save_kwargs, &save_block)
        end
        content
      end
      yield(-> { attempts })
    ensure
      IssueContent.define_singleton_method(:find_or_initialize_by, original_method)
    end

    def test_retry_on_record_not_unique
      issue = Issue.generate!(subject: "retry content unique", description: "body text")
      IssueContent.where(issue_id: issue.id).delete_all

      with_save_raising(ActiveRecord::RecordNotUnique) do |get_attempts|
        perform_enqueued_jobs(only: UpdateIssueContentJob) do
          UpdateIssueContentJob.perform_later(Issue.name, issue.id, "commit")
        end
        assert_equal(2, get_attempts.call)
      end

      content = IssueContent.find_by(issue_id: issue.id)
      assert_not_nil(content)
      assert_equal("retry content unique", content.subject)
    end

    def test_retry_on_deadlocked
      issue = Issue.generate!(subject: "retry content deadlock", description: "body text")
      IssueContent.where(issue_id: issue.id).delete_all

      with_save_raising(ActiveRecord::Deadlocked) do |get_attempts|
        perform_enqueued_jobs(only: UpdateIssueContentJob) do
          UpdateIssueContentJob.perform_later(Issue.name, issue.id, "commit")
        end
        assert_equal(2, get_attempts.call)
      end

      content = IssueContent.find_by(issue_id: issue.id)
      assert_not_nil(content)
      assert_equal("retry content deadlock", content.subject)
    end

    def test_retry_exhausted
      issue = Issue.generate!(subject: "retry content exhausted", description: "body text")
      with_save_raising(ActiveRecord::RecordNotUnique, fail_times: 5) do |get_attempts|
        job = UpdateIssueContentJob.new(Issue.name, issue.id, "commit")
        4.times { job.perform_now }
        assert_raise(ActiveRecord::RecordNotUnique) do
          job.perform_now
        end
        assert_equal(5, get_attempts.call)
      end
    end
  end
end
