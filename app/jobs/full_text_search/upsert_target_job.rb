module FullTextSearch
  class UpsertTargetJob < ActiveJob::Base
    queue_as :full_text_search
    queue_with_priority 15

    discard_on ActiveRecord::RecordNotFound

    # PostgreSQL raises this error when another job moves the same record of
    # `fts_targets` to another partition in parallel.
    # Normally, only `fts_targets` of `Change` are moved.
    # `registered_at` is the partition key and it's updated on each commit for them.
    retry_on ActiveRecord::SerializationFailure

    def perform(mapper_class_name, source_id)
      mapper_class = mapper_class_name.constantize
      source = mapper_class.redmine_class.find(source_id)
      mapper = mapper_class.redmine_mapper(source)
      mapper.upsert_fts_target
    end
  end
end
