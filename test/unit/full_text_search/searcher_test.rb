require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class SearcherTest < ActiveSupport::TestCase
    include PrettyInspectable

    fixtures :attachments
    fixtures :boards
    fixtures :changes
    fixtures :changesets
    fixtures :custom_fields
    fixtures :custom_fields_projects
    fixtures :custom_values
    fixtures :documents
    fixtures :enabled_modules
    fixtures :enumerations
    fixtures :issue_statuses
    fixtures :issues
    fixtures :journals
    fixtures :members
    fixtures :messages
    fixtures :news
    fixtures :projects
    fixtures :projects_trackers
    fixtures :repositories
    fixtures :roles
    fixtures :trackers
    fixtures :users
    fixtures :groups_users
    fixtures :versions
    fixtures :wiki_pages
    fixtures :wikis

    def setup
      Target.destroy_all
      runner = BatchRunner.new
      runner.synchronize

      @user = User.find(4)
      @project = Project.find(1)
    end

    def search(parameters={})
      request = Request.new(parameters)
      request.user = @user
      request.project = @project
      Searcher.new(request).search
    end

    def generate_private_issue(attributes={})
      Issue.generate!({
                        project: @project,
                        subject: "FTS: PRIVATE ISSUE",
                        is_private: true,
                      }.merge(attributes))
    end

    def generate_private_note(attributes={})
      Journal.generate!({
                          journalized: Issue.find(1),
                          user: User.find(3),
                          notes: "FTS: PRIVATE NOTE",
                          private_notes: true,
                        }.merge(attributes))
    end

    class QueryTest < self
      def test_open_issues
        parameters = {
          issues: "1",
          limit: "-1",
        }
        all_issue_targets = search(parameters).records
        open_issue_targets = search(parameters.merge(open_issues: "1")).records
        diff_targets = all_issue_targets - open_issue_targets
        assert_equal(@project.issues.open(false).order(:id).to_a,
                     diff_targets.collect(&:source_record).sort_by(&:id))
      end

      def test_query_expansion
        FtsQueryExpansion.create!(source: "press", destination: "press")
        FtsQueryExpansion.create!(source: "press", destination: "print")
        parameters = {
          q: "press",
        }
        press_or_print_targets = search(parameters).records
        print_issues = @project
                         .issues
                         .where("description LIKE '%print%'")
                         .order(:id)
                         .to_a
        assert_equal(print_issues,
                     press_or_print_targets.collect(&:source_record).sort_by(&:id))
      end

      def test_syntax_error_query
        issue = Issue.generate!(description: "AAA aaa(zzz ZZZ")
        parameters = {
          q: "aaa(zzz",
        }
        targets = search(parameters).records
        assert_equal([issue],
                     targets.collect(&:source_record).sort_by(&:id))
      end
    end

    class CountTest < self
      def count_by_type(parameters={issues: "1"})
        request = Request.new({scope: "all"}.merge(parameters))
        request.user = @user
        result_set = Searcher.new(request).search
        request.search_types.to_h do |type|
          [type, result_set.source_drilldown(type)]
        end
      end

      def test_all_visible
        assert_equal({
                       "issues" => 22,
                       "news" => 2,
                       "documents" => 6,
                       "changesets" => 11,
                       "wiki_pages" => 11,
                       "messages" => 7,
                       "projects" => 4,
                       "changes" => 0,
                       "files" => 4,
                     },
                     count_by_type)
      end

      def test_private_issue_visible
        generate_private_issue(author: @user)
        # The counts are the same regardless of the selected type.
        assert_equal(count_by_type(issues: "1"), count_by_type(news: "1"))
      end

      def test_private_note_visible
        generate_private_note(user: @user)
        # The counts are the same regardless of the selected type.
        assert_equal(count_by_type(issues: "1"), count_by_type(news: "1"))
      end

      def test_only_issues_visible
        Role.find_each do |role|
          role.update!(permissions: [:view_issues])
        end
        assert_equal({
                       "issues" => 22,
                       "news" => 0,
                       "documents" => 0,
                       "changesets" => 0,
                       "wiki_pages" => 0,
                       "messages" => 0,
                       "projects" => 4, # Projects are always visible.
                       "changes" => 0,
                       "files" => 0,
                     },
                     count_by_type)
      end
    end

    class OrderTest < self
      def test_registered_time_desc
        parameters = {
          order_target: "registered_time",
          order_type: "desc",
          messages: "1",
          attachments: "0",
          limit: "-1"
        }
        targets = search(parameters).records
        searched_messages = targets.collect(&:source_record)
        ordered_messages = Message
                             .visible(@user)
                             .order(created_on: :desc)
        assert_equal(ordered_messages, searched_messages)
      end

      def test_registered_time_asc
        parameters = {
          order_target: "registered_time",
          order_type: "asc",
          messages: "1",
          attachments: "0",
          limit: "-1"
        }
        targets = search(parameters).records
        searched_messages = targets.collect(&:source_record)
        ordered_messages = Message
                             .visible(@user)
                             .order(created_on: :asc)
        assert_equal(ordered_messages, searched_messages)
      end

      def test_last_modified_time_desc
        parameters = {
          order_target: "last_modified_time",
          order_type: "desc",
          messages: "1",
          attachments: "0",
          limit: "-1"
        }
        targets = search(parameters).records
        searched_messages = targets.collect(&:source_record)
        ordered_messages = Message
                             .visible(@user)
                             .order(updated_on: :desc)
        assert_equal(ordered_messages, searched_messages)
      end

      def test_last_modified_time_asc
        parameters = {
          order_target: "last_modified_time",
          order_type: "asc",
          messages: "1",
          attachments: "0",
          limit: "-1"
        }
        targets = search(parameters).records
        searched_messages = targets.collect(&:source_record)
        ordered_messages = Message
                             .visible(@user)
                             .order(updated_on: :asc)
        assert_equal(ordered_messages, searched_messages)
      end

      def test_score_desc
        Issue.destroy_all
        issue_with_middle_score = Issue.generate!(description: "word word")
        issue_with_low_score = Issue.generate!(description: "word")
        issue_with_high_score = Issue.generate!(description: "word word word")
        parameters = {
          q: "word",
          order_target: "score",
          order_type: "desc",
          issues: "1",
          limit: "-1"
        }
        targets = search(parameters).records
        searched_issues = targets.collect(&:source_record)
        ordered_issues = [issue_with_high_score, issue_with_middle_score, issue_with_low_score]
        assert_equal(ordered_issues, searched_issues)
      end

      def test_score_asc
        Issue.destroy_all
        issue_with_middle_score = Issue.generate!(description: "word word")
        issue_with_high_score = Issue.generate!(description: "word word word")
        issue_with_low_score = Issue.generate!(description: "word")
        parameters = {
          q: "word",
          order_target: "score",
          order_type: "asc",
          issues: "1",
          limit: "-1"
        }
        targets = search(parameters).records
        searched_issues = targets.collect(&:source_record)
        ordered_issues = [issue_with_low_score, issue_with_middle_score, issue_with_high_score]
        assert_equal(ordered_issues, searched_issues)
      end
    end

    class FileTest < self
      def test_project_attachment_visible
        attachment = Attachment.generate!(container: @project)
        parameters = {
          q: attachment.filename,
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_include(attachment.id,
                       attachment_records.collect(&:source_id))
      end

      def test_project_attachment_invisible_without_view_files
        attachment = Attachment.generate!(container: @project)
        Role.find_each do |role|
          role.remove_permission!(:view_files)
        end
        parameters = {
          q: attachment.filename,
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_not_include(attachment.id,
                           attachment_records.collect(&:source_id))
      end

      def test_version_attachment_visible
        attachment = Attachment.generate!(container: @project.versions.first)
        parameters = {
          q: attachment.filename,
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_include(attachment.id,
                       attachment_records.collect(&:source_id))
      end

      def test_version_attachment_invisible_without_view_files
        attachment = Attachment.generate!(container: @project.versions.first)
        Role.find_each do |role|
          role.remove_permission!(:view_files)
        end
        parameters = {
          q: attachment.filename,
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_not_include(attachment.id,
                           attachment_records.collect(&:source_id))
      end

      def test_files
        issue_attachment = Attachment.generate!(container: Issue.find(1))
        project_attachment = Attachment.generate!(container: @project)
        version_attachment =
          Attachment.generate!(container: @project.versions.first)
        parameters = {
          files: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_include(project_attachment.id,
                       attachment_records.collect(&:source_id))
        assert_include(version_attachment.id,
                       attachment_records.collect(&:source_id))
        assert_not_include(issue_attachment.id,
                           attachment_records.collect(&:source_id))
      end

      def test_not_files
        issue_attachment = Attachment.generate!(container: Issue.find(1))
        project_attachment = Attachment.generate!(container: @project)
        version_attachment =
          Attachment.generate!(container: @project.versions.first)
        parameters = {
          issues: "1",
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_include(issue_attachment.id,
                       attachment_records.collect(&:source_id))
        assert_not_include(project_attachment.id,
                           attachment_records.collect(&:source_id))
        assert_not_include(version_attachment.id,
                           attachment_records.collect(&:source_id))
      end

      def test_files_drilldown
        Attachment.generate!(container: @project)
        Attachment.generate!(container: @project.versions.first)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        n_files =
          Target
            .where(project_id: @project.id,
                   source_type_id: Type.attachment.id,
                   container_type_id: [Type.project.id, Type.version.id])
            .count
        assert_equal(n_files,
                     search(parameters).source_drilldown("files"))
      end
    end

    class ChangeTest < self
      def test_visible
        target = Target.create!(project_id: @project.id,
                                source_id: Change.first.id,
                                source_type_id: Type.change.id,
                                title: "FTS: CHANGE",
                                registered_at: Time.current)
        parameters = {
          q: "CHANGE",
          limit: "-1",
        }
        assert_include(target.title,
                       search(parameters).records.collect(&:title))
      end

      def test_invisible_without_browse_repository
        target = Target.create!(project_id: @project.id,
                                source_id: Change.first.id,
                                source_type_id: Type.change.id,
                                title: "FTS: CHANGE",
                                registered_at: Time.current)
        Role.find_each do |role|
          role.remove_permission!(:browse_repository)
        end
        parameters = {
          q: "CHANGE",
          limit: "-1",
        }
        assert_not_include(target.title,
                           search(parameters).records.collect(&:title))
      end
    end

    class ScopeTest < self
      def test_bookmarks
        request = Request.new(scope: "bookmarks")
        # This user bookmarks projects 1 and 5.
        request.user = User.find(1)
        assert_equal([1, 5], request.target_project_ids.sort)
      end

      def test_my_projects
        request = Request.new(scope: "my_projects")
        request.user = User.find(2)
        assert_equal([1, 2, 5], request.target_project_ids.sort)
      end
    end

    class CustomFieldTest < self
      def test_project_custom_value_invisible_in_project
        custom_field = ProjectCustomField.generate!(searchable: true)
        custom_value = custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                                          customized: @project)
        parameters = {
          files: "1",
          limit: "-1",
        }
        custom_value_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.custom_value.id
        end
        assert_not_include(custom_value.id,
                           custom_value_records.collect(&:source_id))
      end

      def test_invisible_by_role_in_other_project
        # The custom field is visible only to `Role.find(1)`.
        #
        # `User.find(3)` has only `Role.find(2)` in `Project.find(1)`.
        # So the user can't view the custom field there.
        @user = User.find(3)
        # The user also has `Role.find(1)` in another project.
        # But it's unrelated to `Project.find(1)`.
        User.add_to_project(@user, Project.generate!, Role.find(1))
        custom_field = IssueCustomField.generate!(searchable: true,
                                                  visible: false,
                                                  roles: [Role.find(1)])
        custom_value = custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                                          customized: Issue.find(1))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        custom_value_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.custom_value.id
        end
        assert_not_include(custom_value.id,
                           custom_value_records.collect(&:source_id))
      end

      def test_visible_by_role
        @user = User.find(3)
        custom_field = IssueCustomField.generate!(searchable: true,
                                                  visible: false,
                                                  roles: [Role.find(2)])
        custom_value = custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                                          customized: Issue.find(1))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        custom_value_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.custom_value.id
        end
        assert_include(custom_value.id,
                       custom_value_records.collect(&:source_id))
      end
    end

    class OwnIssuesTest < self
      def setup
        super
        # `User.find(3)` has only `Role.find(2)` in `Project.find(1)`.
        # Update `Role.find(2)` so that it can view only own issues.
        @user = User.find(3)
        Role.find(2).update!(issues_visibility: "own")
      end

      def test_own_issue_visible
        issue = Issue.generate!(project: @project,
                                subject: "FTS: OWN ISSUE",
                                author: @user)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_include(issue.subject,
                       search(parameters).records.collect(&:title))
      end

      def test_other_user_issue_invisible
        issue = Issue.generate!(project: @project,
                                subject: "FTS: OTHER'S ISSUE",
                                author: User.find(2))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_not_include(issue.subject,
                           search(parameters).records.collect(&:title))
      end

      def test_own_issue_journal_visible
        issue = Issue.generate!(project: @project,
                                author: @user)
        journal = Journal.generate!(journalized: issue,
                                    user: User.find(2),
                                    notes: "FTS: NOTE")
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_include(journal.id,
                       journal_records.collect(&:source_id))
      end

      def test_other_user_issue_journal_invisible
        issue = Issue.generate!(project: @project,
                                author: User.find(2))
        # The user wrote this note but can't view its issue.
        # For example, the assignee was changed after the user wrote it.
        journal = Journal.generate!(journalized: issue,
                                    user: @user,
                                    notes: "FTS: NOTE")
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_not_include(journal.id,
                           journal_records.collect(&:source_id))
      end

      def test_other_user_issue_attachment_invisible
        issue = Issue.generate!(project: @project,
                                author: User.find(2))
        attachment = Attachment.generate!(container: issue)
        parameters = {
          q: attachment.filename,
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_not_include(attachment.id,
                           attachment_records.collect(&:source_id))
      end

      def test_other_user_issue_custom_value_invisible
        issue = Issue.generate!(project: @project,
                                author: User.find(2))
        custom_field = IssueCustomField.generate!(searchable: true)
        custom_value = custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                                          customized: issue)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        custom_value_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.custom_value.id
        end
        assert_not_include(custom_value.id,
                           custom_value_records.collect(&:source_id))
      end
    end

    class TrackerPermissionTest < self
      def setup
        super
        # `User.find(3)` has only `Role.find(2)` in `Project.find(1)`.
        @user = User.find(3)
        # Update `Role.find(2)` so that it can view only issues of
        # `Tracker.find(1)`.
        role = Role.find(2)
        role.set_permission_trackers(:view_issues, [1])
        role.save!
      end

      def search_source_ids(type, parameters={})
        records = search({issues: "1", limit: "-1"}.merge(parameters)).records
        records = records.find_all do |record|
          record.source_type_id == type.id
        end
        records.collect(&:source_id)
      end

      def generate_issue(tracker, attributes={})
        Issue.generate!({
                          project: @project,
                          tracker: tracker,
                        }.merge(attributes))
      end

      def generate_custom_value(issue)
        custom_field = IssueCustomField.generate!(searchable: true)
        custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                           customized: issue)
      end

      def test_issue_visible
        issue = generate_issue(Tracker.find(1))
        assert_include(issue.id, search_source_ids(Type.issue))
      end

      def test_issue_invisible
        issue = generate_issue(Tracker.find(2))
        assert_not_include(issue.id, search_source_ids(Type.issue))
      end

      def test_journal_visible
        journal = Journal.generate!(journalized: generate_issue(Tracker.find(1)),
                                    notes: "FTS: NOTE")
        assert_include(journal.id, search_source_ids(Type.journal))
      end

      def test_journal_invisible
        journal = Journal.generate!(journalized: generate_issue(Tracker.find(2)),
                                    notes: "FTS: NOTE")
        assert_not_include(journal.id, search_source_ids(Type.journal))
      end

      def test_attachment_visible
        attachment = Attachment.generate!(container: generate_issue(Tracker.find(1)))
        assert_include(attachment.id,
                       search_source_ids(Type.attachment,
                                         q: attachment.filename))
      end

      def test_attachment_invisible
        attachment = Attachment.generate!(container: generate_issue(Tracker.find(2)))
        assert_not_include(attachment.id,
                           search_source_ids(Type.attachment,
                                             q: attachment.filename))
      end

      def test_custom_value_visible
        custom_value = generate_custom_value(generate_issue(Tracker.find(1)))
        assert_include(custom_value.id, search_source_ids(Type.custom_value))
      end

      def test_custom_value_invisible
        custom_value = generate_custom_value(generate_issue(Tracker.find(2)))
        assert_not_include(custom_value.id,
                           search_source_ids(Type.custom_value))
      end

      def test_only_own_issues_visible
        Role.find(2).update!(issues_visibility: "own")
        visible_issue = generate_issue(Tracker.find(1), author: @user)
        invisible_issue = generate_issue(Tracker.find(2), author: @user)
        source_ids = search_source_ids(Type.issue)
        assert_include(visible_issue.id, source_ids)
        assert_not_include(invisible_issue.id, source_ids)
      end

      def test_multiple_roles
        # The user can also view their own issues of all trackers by `Role.find(1)`.
        Role.find(1).update!(issues_visibility: "own")
        Member.find_by(user_id: @user.id, project_id: @project.id).roles << Role.find(1)
        # `Role.find(2)` can't view issues of `Tracker.find(2)`.
        # But the user can view their own ones by `Role.find(1)`.
        own_issue = generate_issue(Tracker.find(2), author: @user)
        other_user_issue = generate_issue(Tracker.find(2), author: User.find(2))
        assert_include(own_issue.id, search_source_ids(Type.issue))
        assert_not_include(other_user_issue.id, search_source_ids(Type.issue))
      end

      def setup_roles_for_private_issue
        # The user can view both public and private issues of only
        # `Tracker.find(1)` by `Role.find(2)`.
        role2 = Role.find(2)
        role2.issues_visibility = "all"
        role2.set_permission_trackers(:view_issues, [1])
        role2.save!
        # The user can also view issues of all trackers by `Role.find(1)`.
        # But private issues created by other users are invisible.
        role1 = Role.find(1)
        role1.issues_visibility = "default"
        role1.set_permission_trackers(:view_issues, :all)
        role1.save!
        Member.find_by(user_id: @user.id, project_id: @project.id).roles << role1
      end

      def test_multiple_roles_private_issue
        setup_roles_for_private_issue
        visible_issue = generate_issue(Tracker.find(1), is_private: true)
        invisible_issue = generate_issue(Tracker.find(2), is_private: true)
        assert_include(visible_issue.id, search_source_ids(Type.issue))
        assert_not_include(invisible_issue.id, search_source_ids(Type.issue))
      end

      def test_multiple_roles_private_issue_journal
        setup_roles_for_private_issue
        visible_issue = generate_issue(Tracker.find(1), is_private: true)
        visible_journal = Journal.generate!(journalized: visible_issue,
                                            notes: "FTS: NOTE")
        invisible_issue = generate_issue(Tracker.find(2), is_private: true)
        invisible_journal = Journal.generate!(journalized: invisible_issue,
                                              notes: "FTS: NOTE")
        assert_include(visible_journal.id, search_source_ids(Type.journal))
        assert_not_include(invisible_journal.id, search_source_ids(Type.journal))
      end
    end

    class PrivateIssueTest < self
      def test_invisible
        issue = generate_private_issue(author: User.find(2))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_not_include(issue.subject,
                           search(parameters).records.collect(&:title))
      end

      def test_invisible_by_anonymous_user
        # Anonymous users cannot view issues they created themselves.
        @user = User.anonymous
        issue = generate_private_issue(author: @user)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_not_include(issue.subject,
                           search(parameters).records.collect(&:title))
      end

      def test_visible_by_author
        issue = generate_private_issue(author: @user)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_include(issue.subject,
                       search(parameters).records.collect(&:title))
      end

      def test_visible_by_assigned_user
        # An assignee must be a member of the project.
        # Since `@user = User.find(4)` is not a member, use `User.find(3)` instead.
        @user = User.find(3)
        issue = generate_private_issue(author: User.find(2),
                                       assigned_to: @user)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_include(issue.subject,
                       search(parameters).records.collect(&:title))
      end

      def test_visible_by_assigned_group
        # User.find(8) belongs to Group.find(11) and Group.find(11) is a member
        # of Project.find(2).
        @project = Project.find(2)
        @user = User.find(8)
        issue = nil
        with_settings(:issue_group_assignment => "1") do
          issue = generate_private_issue(author: User.find(2),
                                         assigned_to: Group.find(11))
        end
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_include(issue.subject,
                       search(parameters).records.collect(&:title))
      end

      def test_visible_by_all_issues_visibility_role
        # Use `User.find(2)`, as `role.issues_visibility == "all"`.
        @user = User.find(2)
        issue = generate_private_issue(author: User.find(3))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_include(issue.subject,
                       search(parameters).records.collect(&:title))
      end

      def test_attachment_invisible
        issue = generate_private_issue(author: User.find(2))
        attachment = Attachment.generate!(container: issue)
        parameters = {
          issues: "1",
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_not_include(attachment.id,
                           attachment_records.collect(&:source_id))
      end

      def test_attachment_visible_by_author
        issue = generate_private_issue(author: @user)
        attachment = Attachment.generate!(container: issue)
        parameters = {
          issues: "1",
          attachments: "1",
          limit: "-1",
        }
        attachment_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.attachment.id
        end
        assert_include(attachment.id,
                       attachment_records.collect(&:source_id))
      end

      def test_custom_value_invisible
        issue = generate_private_issue(author: User.find(2))
        custom_field = IssueCustomField.generate!(searchable: true)
        custom_value = custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                                          customized: issue)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        custom_value_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.custom_value.id
        end
        assert_not_include(custom_value.id,
                           custom_value_records.collect(&:source_id))
      end

      def test_custom_value_visible_by_author
        issue = generate_private_issue(author: @user)
        custom_field = IssueCustomField.generate!(searchable: true)
        custom_value = custom_field.custom_values.create!(value: "FTS CUSTOM FIELD",
                                                          customized: issue)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        custom_value_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.custom_value.id
        end
        assert_include(custom_value.id,
                       custom_value_records.collect(&:source_id))
      end

      def test_visible_by_admin
        @user = User.find(1)
        issue = generate_private_issue(author: User.find(3))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        assert_include(issue.subject,
                       search(parameters).records.collect(&:title))
      end

      def test_journal_invisible
        issue = generate_private_issue(author: User.find(2))
        # A normal note (`private_notes = false`) on a private issue
        journal = Journal.generate!(journalized: issue,
                                    user: User.find(2),
                                    notes: "FTS: NOTE")
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_not_include(journal.id,
                           journal_records.collect(&:source_id))
      end

      def test_journal_visible_by_all_issues_visibility_role
        # Use `User.find(2)`, as `role.issues_visibility == "all"`.
        @user = User.find(2)
        issue = generate_private_issue(author: User.find(3))
        journal = generate_private_note(journalized: issue,
                                        user: User.find(3))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_include(journal.id,
                       journal_records.collect(&:source_id))
      end
    end

    class PrivateNoteTest < self
      def test_invisible
        journal = generate_private_note
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_not_include(journal.id,
                           journal_records.collect(&:source_id))
      end

      def test_visible_by_view_private_notes_permission
        # Use `User.find(2)`.
        # For users who have `view_private_notes`.
        @user = User.find(2)
        journal = generate_private_note(user: User.find(3))
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_include(journal.id,
                       journal_records.collect(&:source_id))
      end

      def test_visible_by_author
        @user = User.find(3)
        journal = generate_private_note(user: @user)
        parameters = {
          issues: "1",
          limit: "-1",
        }
        journal_records = search(parameters).records.find_all do |record|
          record.source_type_id == Type.journal.id
        end
        assert_include(journal.id,
                       journal_records.collect(&:source_id))
      end
    end
  end
end
