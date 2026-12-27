require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class UpsertTargetJobTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def queue_adapter_for_test
      ActiveJob::QueueAdapters::TestAdapter.new
    end

    def with_upsert_raising(error_class, fail_times: 1)
      attempts = 0
      original_method = IssueMapper.method(:redmine_mapper)
      IssueMapper.define_singleton_method(:redmine_mapper) do |record|
        mapper = original_method.call(record)
        original_upsert = mapper.class.instance_method(:upsert_fts_target)
        mapper.define_singleton_method(:upsert_fts_target) do |*args, **kwargs, &block|
          attempts += 1
          raise error_class.new("transient race") if attempts <= fail_times
          original_upsert.bind_call(self, *args, **kwargs, &block)
        end
        mapper
      end
      yield(-> { attempts })
    ensure
      IssueMapper.define_singleton_method(:redmine_mapper, original_method)
    end

    def test_retry_on_record_not_unique
      issue = Issue.generate!(subject: "retry upsert unique")
      Target.where(source_id: issue.id, source_type_id: Type.issue.id).delete_all

      with_upsert_raising(ActiveRecord::RecordNotUnique) do |get_attempts|
        perform_enqueued_jobs(only: UpsertTargetJob) do
          UpsertTargetJob.perform_later(IssueMapper.name, issue.id)
        end
        assert_equal(2, get_attempts.call)
      end

      target = Target.find_by(source_id: issue.id, source_type_id: Type.issue.id)
      assert_not_nil(target)
      assert_equal("retry upsert unique", target.title)
    end

    def test_retry_on_deadlocked
      issue = Issue.generate!(subject: "retry upsert deadlock")
      Target.where(source_id: issue.id, source_type_id: Type.issue.id).delete_all

      with_upsert_raising(ActiveRecord::Deadlocked) do |get_attempts|
        perform_enqueued_jobs(only: UpsertTargetJob) do
          UpsertTargetJob.perform_later(IssueMapper.name, issue.id)
        end
        assert_equal(2, get_attempts.call)
      end

      target = Target.find_by(source_id: issue.id, source_type_id: Type.issue.id)
      assert_not_nil(target)
      assert_equal("retry upsert deadlock", target.title)
    end

    def test_retry_exhausted
      issue = Issue.generate!(subject: "retry upsert exhausted")
      with_upsert_raising(ActiveRecord::RecordNotUnique, fail_times: 5) do |get_attempts|
        job = UpsertTargetJob.new(IssueMapper.name, issue.id)
        4.times { job.perform_now }
        assert_raise(ActiveRecord::RecordNotUnique) do
          job.perform_now
        end
        assert_equal(5, get_attempts.call)
      end
    end
  end
end
