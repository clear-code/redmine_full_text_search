module FullTextSearch
  class ExtractTextJob < ActiveJob::Base
    queue_as :full_text_search
    queue_with_priority 15

    discard_on ActiveRecord::RecordNotFound

    def perform(id)
      target = Target.find_by_id_using_btree!(id)
      mapper = target.mapper.redmine_mapper
      mapper.extract_text
    end
  end
end
