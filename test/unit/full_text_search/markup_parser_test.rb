require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class MarkupParserTest < ActiveSupport::TestCase

    def teardown
      MarkupParser.reset_cache!
    end

    def test_parse_blank_skips_controller_initialization
      project = Project.find(1)
      issue = Issue.new(project: project, description: "   ")
      parser = MarkupParser.new(project)

      text, tag_ids = parser.parse(issue, :description)
      assert_equal(["", []], [text, tag_ids])
      assert_nil(parser.controller)
    end

    def test_parse_reuses_thread_local_controller
      project = Project.find(1)
      issue1 = Issue.new(project: project, description: "First *issue* body")
      issue2 = Issue.new(project: project, description: "Second _issue_ body")

      parser1 = MarkupParser.new(project)
      text1, = parser1.parse(issue1, :description)
      parser2 = MarkupParser.new(project)
      text2, = parser2.parse(issue2, :description)

      assert_includes(text1, "First")
      assert_includes(text2, "Second")
      assert_same(parser1.controller, parser2.controller)
    end
  end
end
