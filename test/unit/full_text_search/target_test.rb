require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class TargetTest < ActiveSupport::TestCase
    def test_tagged
      Target.destroy_all
      issue = Issue.generate!(tracker_id: 1)
      Issue.generate!(tracker_id: 2)
      targets = Target.where(source_type_id: Type.issue.id)
      assert_equal([issue.to_fts_target.id],
                   targets.tagged(Tag.tracker(1).id).pluck(:id))
    end
  end
end
