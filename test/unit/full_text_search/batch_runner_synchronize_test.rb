require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class BatchRunnerSynchronizeTest < ActiveSupport::TestCase
    include PrettyInspectable
    include SubversionRepositoryBuilder

    def setup
      Target.destroy_all
      runner = BatchRunner.new
      runner.synchronize
    end

    def test_new
      issue = Issue.generate!
      target = Target.where(source_type_id: Type.issue.id,
                            source_id: issue.id).first
      target.destroy!
      runner = BatchRunner.new
      assert_difference("Target.count") do
        runner.synchronize
      end
    end

    def test_new_subversion_repository
      project = Project.find(3)
      url = self.class.subversion_repository_url
      repository = Repository::Subversion.create(:project => project,
                                                 :url => url)
      repository.fetch_changesets
      repository_info = RepositoryInfo.new(repository)
      Target.changes.destroy_all
      runner = BatchRunner.new
      assert_difference("Target.count", repository_info.files.size) do
        runner.synchronize
      end
    end

    def test_subversion_repository
      project = Project.find(3)
      url = self.class.subversion_repository_url
      repository = Repository::Subversion.create(:project => project,
                                                 :url => url)
      repository.fetch_changesets
      repository_info = RepositoryInfo.new(repository)
      Target.changes.destroy_all
      runner = BatchRunner.new
      # Including only the latest files at the default branch.
      assert_difference("Target.count", repository_info.files.size) do
        runner.synchronize_repositories(project: project)
      end
    end

    def test_subversion_repository_sub_path
      project = Project.find(3)
      url = "#{self.class.subversion_repository_url}/subversion_test"
      repository = Repository::Subversion.create(:project => project,
                                                 :url => url)
      repository.fetch_changesets
      repository_info = RepositoryInfo.new(repository)
      Target.changes.destroy_all
      runner = BatchRunner.new
      assert_difference("Target.count", repository_info.files.size) do
        runner.synchronize_repositories(project: project)
      end
    end

    def test_subversion_repository_moved_directory
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repository_url = build_move_directory_repository(dir)
        repository = Repository::Subversion.create(:project => project,
                                                   :url => repository_url)
        repository.fetch_changesets

        a_target = Target.find_by(title: "/renamed/a.txt@2")
        b_target = Target.find_by(title: "/renamed/b.txt@2")
        assert_not_nil(a_target, "Expected /renamed/a.txt@2 to be indexed")
        assert_not_nil(b_target, "Expected /renamed/b.txt@2 to be indexed")
        runner = BatchRunner.new
        assert_no_difference("Target.count") do
          runner.synchronize_repositories(project: project)
        end
        assert_equal([a_target.id, b_target.id],
                     [
                       Target.find_by(title: "/renamed/a.txt@2").id,
                       Target.find_by(title: "/renamed/b.txt@2").id,
                     ])
      end
    end

    def test_subversion_repository_deleted_directory
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repository_url = build_delete_directory_repository(dir)
        repository = Repository::Subversion.create(:project => project,
                                                   :url => repository_url)
        repository.fetch_changesets

        runner = BatchRunner.new
        runner.synchronize(project: project)
        assert_equal([],
                     Target
                       .where(container_id: repository.id,
                              container_type_id: Type.repository.id)
                       .pluck(:title))
      end
    end

    def test_subversion_repository_replaced_directory
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repository_url = build_replace_directory_with_move_repository(dir)
        repository = Repository::Subversion.create(:project => project,
                                                   :url => repository_url)
        repository.fetch_changesets

        c_target = Target.find_by(title: "/dir/c.txt@3")
        assert_not_nil(c_target, "Expected /dir/c.txt@3 to be indexed")
        runner = BatchRunner.new
        assert_no_difference("Target.count") do
          runner.synchronize(project: project)
        end
        assert_equal(c_target.id,
                     Target.find_by(title: "/dir/c.txt@3").id)
      end
    end

    def test_subversion_repository_xml_special_character_file
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repository_url = build_xml_special_character_file_repository(dir)
        repository = Repository::Subversion.create(:project => project,
                                                   :url => repository_url)
        repository.fetch_changesets
        Target.changes.destroy_all
        runner = BatchRunner.new
        runner.synchronize_repositories(project: project)
        assert_equal([
                       "/dir/a&b.txt@2",
                       "/dir/a.txt@1",
                       "/dir/b.txt@1",
                     ],
                     Target.changes.where(container_id: repository.id).pluck(:title).sort)
      end
    end

    def test_subversion_repository_list_failure
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repository_url = create_test_repository(dir)
        repository = Repository::Subversion.create(:project => project,
                                                   :url => repository_url)
        repository.fetch_changesets

        FileUtils.rm_rf(File.join(dir, "repository"))
        runner = BatchRunner.new
        assert_no_difference("Target.count") do
          runner.synchronize_repositories(project: project)
        end
      end
    end

    def test_subversion_repository_subtree_split_and_memoized_lineage
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repo_path = File.join(dir, "repo")
        wc_path = File.join(dir, "wc")
        repo_url = "file://#{repo_path}"
        system("svnadmin", "create", repo_path, exception: true)
        system("svn", "checkout", "-q", repo_url, wc_path, exception: true)
        FileUtils.mkdir_p(File.join(wc_path, "trunk", "mod_a"))
        FileUtils.mkdir_p(File.join(wc_path, "branches", "feat A&B"))
        FileUtils.mkdir_p(File.join(wc_path, "tags", "v1"))
        File.write(File.join(wc_path, "root.txt"), "root body\n")
        File.write(File.join(wc_path, "trunk", "mod_a", "a&b.txt"), "trunk body\n")
        File.write(File.join(wc_path, "branches", "feat A&B", "b.txt"), "branch body\n")
        File.write(File.join(wc_path, "tags", "v1", "t.txt"), "tag body\n")
        system("svn", "add", "-q",
               File.join(wc_path, "root.txt"),
               File.join(wc_path, "trunk"),
               File.join(wc_path, "branches"),
               File.join(wc_path, "tags"),
               exception: true)
        system("svn", "commit", "-q", "-m", "initial tree", wc_path, exception: true)
        system("svn", "move", "-q",
               File.join(wc_path, "trunk", "mod_a"),
               File.join(wc_path, "trunk", "mod_renamed"),
               exception: true)
        system("svn", "commit", "-q", "-m", "move mod_a", wc_path, exception: true)

        repository = Repository::Subversion.create(:project => project,
                                                   :url => repo_url)
        repository.fetch_changesets
        Target.changes.destroy_all

        runner = BatchRunner.new(parallel: 1, subtree_split_threshold: 0)
        runner.synchronize_repositories(project: project)
        assert_equal([
                       "/branches/feat A&B/b.txt@1",
                       "/root.txt@1",
                       "/tags/v1/t.txt@1",
                       "/trunk/mod_renamed/a&b.txt@2",
                     ],
                     Target.changes.pluck(:title).sort)
      end
    end

    def test_trace_ops_by_ancestor_memoization_parity
      runner = BatchRunner.new
      moves_by_dir = {
        "/trunk/mod_v2" => [[20, "20", "/trunk/mod_v2", "/trunk/mod_v1", 19, Time.utc(2026, 1, 20), 0]],
        "/trunk/mod_v1" => [[10, "10", "/trunk/mod_v1", "/trunk/mod_v0", 9, Time.utc(2026, 1, 10), 0]],
      }
      memo = {}
      paths = [
        "/trunk/mod_v2/sub/a.rb",
        "/trunk/mod_v2/sub/b.rb",
        "/trunk/mod_v2/sub/c.rb",
        "/trunk/mod_v2/other/d.rb",
        "/root.txt",
      ]
      paths.each do |p|
        [5, 10, 15, 20, 25].each do |lrev|
          expected = runner.send(:trace_ops_by_ancestor, p, lrev, moves_by_dir, 20, include_self: false, memo: nil)
          actual = runner.send(:trace_ops_by_ancestor, p, lrev, moves_by_dir, 20, include_self: false, memo: memo)
          if expected.nil?
            assert_nil(actual, "Mismatch for path=#{p} lrev=#{lrev}")
          else
            assert_equal(expected, actual, "Mismatch for path=#{p} lrev=#{lrev}")
          end
        end
      end
      assert_equal(["/trunk/mod_v0/sub/a.rb", 20, "20", Time.utc(2026, 1, 20)],
                   runner.send(:trace_ops_by_ancestor, "/trunk/mod_v2/sub/a.rb", 5, moves_by_dir, 20, include_self: false, memo: memo))
    end


    def test_subversion_repository_moved_dir_revision_parity
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        repo_path = File.join(dir, "repo")
        wc_path = File.join(dir, "wc")
        repo_url = "file://#{repo_path}"
        system("svnadmin", "create", repo_path, exception: true)
        system("svn", "checkout", "-q", repo_url, wc_path, exception: true)
        FileUtils.mkdir_p(File.join(wc_path, "src_dir"))
        File.write(File.join(wc_path, "src_dir", "item.txt"), "v1\n")
        system("svn", "add", "-q", File.join(wc_path, "src_dir"), exception: true)
        system("svn", "commit", "-q", "-m", "r1 add src_dir/item.txt", wc_path, exception: true)
        system("svn", "move", "-q",
               File.join(wc_path, "src_dir"),
               File.join(wc_path, "dst_dir"),
               exception: true)
        system("svn", "commit", "-q", "-m", "r2 move src_dir -> dst_dir", wc_path, exception: true)
        # Re-create src_dir/item.txt at a later revision (> move_rev) to verify
        # dst_dir/item.txt resolves to the pre-move Change (r1), not r3.
        FileUtils.mkdir_p(File.join(wc_path, "src_dir"))
        File.write(File.join(wc_path, "src_dir", "item.txt"), "v3 new\n")
        system("svn", "add", "-q", File.join(wc_path, "src_dir"), exception: true)
        system("svn", "commit", "-q", "-m", "r3 recreate src_dir/item.txt", wc_path, exception: true)

        repository = Repository::Subversion.create(:project => project,
                                                   :url => repo_url)
        repository.fetch_changesets
        r1_change = Change.joins(:changeset)
                          .find_by!(changesets: {repository_id: repository.id, revision: "1"},
                                    path: "/src_dir/item.txt")
        r3_change = Change.joins(:changeset)
                          .find_by!(changesets: {repository_id: repository.id, revision: "3"},
                                    path: "/src_dir/item.txt")

        Target.changes.where(container_id: repository.id).destroy_all
        runner = BatchRunner.new(parallel: 1, subtree_split_threshold: 0)
        runner.synchronize_repositories(project: project)

        r1_target = Target.find_by!(source_id: r1_change.id, source_type_id: Type.change.id)
        r3_target = Target.find_by!(source_id: r3_change.id, source_type_id: Type.change.id)
        assert_equal("/dst_dir/item.txt@2", r1_target.title)
        assert_equal("/src_dir/item.txt@3", r3_target.title)
      end
    end

    def test_new_git_repository
      unless Target.multiple_column_unique_key_update_is_supported?
        skip("Need Mroonga 9.05 or later")
      end
      project = Project.find(3)
      url = self.class.repository_path("git")
      repository = Repository::Git.create(:project => project,
                                          :url => url)
      repository.fetch_changesets
      Target.changes.destroy_all
      runner = BatchRunner.new
      # Including only the latest files at all branches.
      assert_difference("Target.count", 13) do
        runner.synchronize
      end
    end

    def test_git_repository
      unless Target.multiple_column_unique_key_update_is_supported?
        skip("Need Mroonga 9.05 or later")
      end
      project = Project.find(3)
      url = self.class.repository_path("git")
      repository = Repository::Git.create(:project => project,
                                          :url => url)
      repository.fetch_changesets
      Target.changes.destroy_all
      runner = BatchRunner.new
      assert_difference("Target.count", 9) do
        runner.synchronize_repositories(project: project)
      end
    end

    def test_git_repository_list_failure
      project = Project.find(3)
      Dir.mktmpdir do |dir|
        url = File.join(dir, "git")
        FileUtils.cp_r(self.class.repository_path("git"), url)
        repository = Repository::Git.create(:project => project,
                                            :url => url)
        repository.fetch_changesets

        FileUtils.rm_rf(url)
        runner = BatchRunner.new
        assert_no_difference("Target.count") do
          runner.synchronize_repositories(project: project)
        end
      end
    end

    def test_orphan
      issue = Issue.generate!
      target = Target.where(source_type_id: Type.issue.id,
                            source_id: issue.id).first
      issue.delete
      runner = BatchRunner.new
      assert_difference("Target.count", -1) do
        runner.synchronize
      end
    end

    def test_outdated_missing_record
      issue = Issue.generate!
      targets = Target.where(source_type_id: Type.issue.id,
                             source_id: issue.id)
      # Simulate that the issue is deleted after outdated targets are selected.
      issue.delete
      IssueMapper.stubs(:orphan_fts_targets).returns(Target.none)
      IssueMapper.stubs(:outdated_fts_targets).returns(targets)

      runner = BatchRunner.new
      assert_no_difference("Target.count") do
        runner.synchronize
      end
    end

    def test_outdated
      issue = Issue.generate!
      issue.reload
      target = Target.where(source_type_id: Type.issue.id,
                            source_id: issue.id).first
      target.last_modified_at -= 1
      target.save!
      runner = BatchRunner.new
      n_targets = Target.count
      runner.synchronize
      target.reload
      assert_equal([
                     n_targets,
                     issue.updated_on,
                   ],
                   [
                     Target.count,
                     target.last_modified_at,
                   ])
    end

    def test_attachment_document
      attachments = Attachment.where(container_type: "Document")
      runner = BatchRunner.new
      runner.synchronize
      attachment_type_id = FullTextSearch::Type[Attachment].id
      document_type_id = FullTextSearch::Type[Document].id
      expected_targets = attachments.collect do |attachment|
        Target.find_by(source_type_id: attachment_type_id,
                       source_id: attachment.id)
      end
      assert_equal(expected_targets.sort_by(&:id),
                   Target.
                     where(source_type_id: attachment_type_id,
                           container_type_id: document_type_id).
                     order(:id))
    end

    def test_attachment_news
      # There are no attachments of news in fixtures.
      attachment = Attachment.generate!(container: News.first)
      attachment_type_id = FullTextSearch::Type[Attachment].id
      news_type_id = FullTextSearch::Type[News].id
      Target.where(source_type_id: attachment_type_id,
                   source_id: attachment.id).destroy_all

      runner = BatchRunner.new
      runner.synchronize
      expected_targets = [
        Target.find_by(source_type_id: attachment_type_id,
                       source_id: attachment.id),
      ]
      assert_equal(expected_targets.sort_by(&:id),
                   Target
                     .where(source_type_id: attachment_type_id,
                            container_type_id: news_type_id)
                     .order(:id))
    end

    def test_attachment_version
      attachments = Attachment.where(container_type: "Version")
      runner = BatchRunner.new
      runner.synchronize
      attachment_type_id = FullTextSearch::Type[Attachment].id
      version_type_id = FullTextSearch::Type[Version].id
      expected_targets = attachments.collect do |attachment|
        Target.find_by(source_type_id: attachment_type_id,
                       source_id: attachment.id)
      end
      assert_equal(expected_targets.sort_by(&:id),
                   Target
                     .where(source_type_id: attachment_type_id,
                            container_type_id: version_type_id)
                     .order(:id))
    end

    def test_archived_attachment_document
      attachment = Attachment.where(container_type: "Document").first
      attachment.container.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_attachment_issue
      attachment = Attachment.where(container_type: "Issue").first
      attachment.container.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_attachment_project
      attachment = Attachment.where(container_type: "Project").first
      attachment.container.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_attachment_message
      attachment = Attachment.where(container_type: "Message").first
      attachment.container.board.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_attachment_news
      # There are no attachments of news in fixtures.
      attachment = Attachment.generate!(container: News.first)
      attachment.container.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_attachment_version
      attachment = Attachment.where(container_type: "Version").first
      attachment.container.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_attachment_wiki_page
      attachment = Attachment.where(container_type: "WikiPage").first
      attachment.container.wiki.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_change
      change = Change.find(1)
      change.changeset.repository.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_changeset
      changeset = Changeset.find(101)
      changeset.repository.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_custom_value_issue
      searchable_custom_field =
        CustomField
          .where(searchable: true)
          .where(type: "IssueCustomField")
          .first
      custom_value = CustomValue.find_by(custom_field: searchable_custom_field)
      custom_value.customized.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_custom_value_project
      project = Project.find(1)
      custom_field = ProjectCustomField.generate!(searchable: true)
      custom_value = custom_field.custom_values.create!(value: "Hello",
                                                        customized: project)
      project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_document
      document = Document.find(1)
      document.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_issue
      issue = Issue.find(1)
      issue.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_journal
      journal = Journal.find(1)
      journal.journalized.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_message
      message = Message.find(1)
      message.board.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_news
      news = News.find(1)
      news.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_project
      project = Project.find(1)
      project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end

    def test_archived_wiki_page
      wiki_page = WikiPage.find(1)
      wiki_page.wiki.project.archive
      runner = BatchRunner.new
      runner.synchronize
      not_archived_projects = Project.where.not(status: Project::STATUS_ARCHIVED)
      assert_equal([],
                   Target.pluck(:project_id) - not_archived_projects.pluck(:id))
    end
  end

  class BatchRunnerSynchronizeTestLater < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def queue_adapter_for_test
      ActiveJob::QueueAdapters::TestAdapter.new
    end

    def test_bulk_enqueue
      Target.destroy_all
      project = Project.find(1)
      expected_batch_sizes = FullTextSearch.resolver.collect do |_redmine_class, mapper_class|
        mapper_class.not_mapped_redmine_records(project: project).count
      end
      expected_batch_sizes.reject!(&:zero?)
      batch_sizes = []
      # Collect the number of jobs enqueued by each `ActiveJob.perform_all_later`.
      callback = lambda do |event|
        batch_sizes << event.payload[:jobs].size
      end
      runner = BatchRunner.new
      ActiveSupport::Notifications.subscribed(callback,
                                              "enqueue_all.active_job") do
        runner.synchronize(project: project, upsert: :later)
      end
      assert_equal(expected_batch_sizes, batch_sizes)
    end
  end

  class BatchRunnerJobPriorityTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def queue_adapter_for_test
      ActiveJob::QueueAdapters::TestAdapter.new
    end

    def test_synchronize_priority
      Target.destroy_all
      runner = BatchRunner.new
      expected_priority =
        ExtractTextJob.priority + BatchRunner::SYNCHRONIZE_PRIORITY_OFFSET
      assert_enqueued_with(job: ExtractTextJob,
                           priority: expected_priority) do
        runner.synchronize(project: Project.find(1),
                           extract_text: :later)
      end
    end

    def test_synchronize_priority_upsert_later
      Target.destroy_all
      runner = BatchRunner.new
      expected_priority =
        UpsertTargetJob.priority + BatchRunner::SYNCHRONIZE_PRIORITY_OFFSET
      assert_enqueued_with(job: UpsertTargetJob,
                           priority: expected_priority) do
        runner.synchronize(project: Project.find(1),
                           upsert: :later)
      end
    end

    def test_reload_priority
      Target.destroy_all
      runner = BatchRunner.new
      runner.synchronize(project: Project.find(1))
      expected_priority =
        ExtractTextJob.priority + BatchRunner::RELOAD_PRIORITY_OFFSET
      assert_enqueued_with(job: ExtractTextJob,
                           priority: expected_priority) do
        runner.reload_fts_targets(project: Project.find(1),
                                  type: Attachment,
                                  extract_text: :later)
      end
    end
  end
end
