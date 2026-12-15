module FullTextSearch
  class ExtractTextJob < ActiveJob::Base
    queue_as :full_text_search
    queue_with_priority 15

    MAX_ATTEMPTS = 3

    discard_on ActiveRecord::RecordNotFound
    retry_on(*TextExtractor::RETRYABLE_ERRORS,
             wait: 5.minutes,
             attempts: MAX_ATTEMPTS)

    def perform(id)
      target = Target.find(id)
      mapper = target.mapper.redmine_mapper
      mapper.extract_text(retryable: retryable?)
    end

    private
    def retryable?
      # We can't use `retry_on` with the inline adapter.
      if self.class.queue_adapter.is_a?(ActiveJob::QueueAdapters::InlineAdapter)
        return false
      end
      # `target` isn't marked as error with `retryable: true`.
      # So we use `retryable: false` on the last attempt.
      executions < MAX_ATTEMPTS
    end
  end
end
