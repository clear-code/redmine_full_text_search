require File.expand_path('../../../test_helper', __FILE__)

class FullTextSearch::RequestTest < ActiveSupport::TestCase
  LATE_REGISTERED_TYPE = "late_registered_search_type"

  def teardown
    Redmine::Search.available_search_types.delete(LATE_REGISTERED_TYPE)
  end

  def test_late_registered_search_type
    # Load the class before the type is registered, as production eager loading does.
    request_class = FullTextSearch::Request
    Redmine::Search.available_search_types << LATE_REGISTERED_TYPE

    request = request_class.new({})

    assert_equal(1, request.issues)
    assert_not(request.respond_to?("#{LATE_REGISTERED_TYPE}="))
    assert_not_includes(request.search_types, LATE_REGISTERED_TYPE)
  end
end
