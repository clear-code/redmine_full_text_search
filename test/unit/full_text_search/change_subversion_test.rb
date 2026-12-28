require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class ChangeSubversionTest < ActiveSupport::TestCase
    include NullValues
    include PrettyInspectable
    include SubversionRepositoryBuilder
    include TimeValue

    def setup
      @project = Project.find(3)
    end

    def test_fetch_changesets
      url = self.class.subversion_repository_url
      repository = Repository::Subversion.create(:project => @project,
                                                 :url => url)
      repository.fetch_changesets
      repository_info = RepositoryInfo.new(repository)
      files = repository_info.files.collect do |file|
        change = Change.joins(:changeset)
          .where(path: "/#{file}", changesets: {repository_id: repository.id})
          .order(:id)
          .last
        "#{change.path}@#{change.changeset.identifier}"
      end
      records = Target.
                  where(container_id: repository.id,
                        container_type_id: Type.repository.id).
                  order(source_id: :asc)
      first_change = Change.find_by!(path: "/subversion_test/.project")
      assert_equal([
                     files.sort,
                     {
                       "project_id" => @project.id,
                       "source_id" => first_change.id,
                       "source_type_id" => Type.change.id,
                       "last_modified_at" => parse_time("2007-09-10T16:54:52.203Z"),
                       "registered_at" => parse_time("2007-09-10T16:54:52.203Z"),
                       "container_id" => repository.id,
                       "container_type_id" => Type.repository.id,
                       "title" => "#{first_change.path}@#{first_change.changeset.identifier}",
                       "content" => <<-PROJECT,
<?xml version="1.0" encoding="UTF-8"?>\r
<projectDescription>\r
	<name>subversion_test</name>\r
	<comment></comment>\r
	<projects>\r
	</projects>\r
	<buildSpec>\r
	</buildSpec>\r
	<natures>\r
	</natures>\r
</projectDescription>\r
                       PROJECT
                       "custom_field_id" => null_number,
                       "is_private" => null_boolean,
                       "is_container_private" => null_boolean,
                       "tag_ids" => [],
                     },
                   ],
                   [
                     records.collect(&:title).sort,
                     records.first.attributes.except("id"),
                   ])
    end

    def test_fetch_changesets_sub_path
      url = "#{self.class.subversion_repository_url}/subversion_test"
      repository = Repository::Subversion.create(:project => @project,
                                                 :url => url)
      repository.fetch_changesets
      repository_info = RepositoryInfo.new(repository)
      sub_path_files = repository_info.files.collect do |file|
        change = Change.joins(:changeset)
          .where(path: "/subversion_test/#{file}", changesets: {repository_id: repository.id})
          .order(:id)
          .last
        "#{change.path}@#{change.changeset.identifier}"
      end
      records = Target.
                  where(container_id: repository.id,
                        container_type_id: Type.repository.id).
                  order(source_id: :asc)
      first_change = Change.find_by!(path: "/subversion_test/.project")
      assert_equal([
                     sub_path_files.sort,
                     {
                       "project_id" => @project.id,
                       "source_id" => first_change.id,
                       "source_type_id" => Type.change.id,
                       "last_modified_at" => parse_time("2007-09-10T16:54:52.203Z"),
                       "registered_at" => parse_time("2007-09-10T16:54:52.203Z"),
                       "container_id" => repository.id,
                       "container_type_id" => Type.repository.id,
                       "title" => "#{first_change.path}@#{first_change.changeset.identifier}",
                       "content" => <<-PROJECT,
<?xml version="1.0" encoding="UTF-8"?>\r
<projectDescription>\r
	<name>subversion_test</name>\r
	<comment></comment>\r
	<projects>\r
	</projects>\r
	<buildSpec>\r
	</buildSpec>\r
	<natures>\r
	</natures>\r
</projectDescription>\r
                       PROJECT
                       "custom_field_id" => null_number,
                       "is_private" => null_boolean,
                       "is_container_private" => null_boolean,
                       "tag_ids" => [],
                     },
                   ],
                   [
                     records.collect(&:title).sort,
                     records.first.attributes.except("id"),
                   ])
    end

    def test_move_directory
      Dir.mktmpdir do |dir|
        repository_url = build_move_directory_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        move_changeset = repository.changesets.find_by!(revision: "2")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => original_a_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/renamed/a.txt@2",
            "content" => "FILE: a.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          {
            "project_id" => @project.id,
            "source_id" => original_b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/renamed/b.txt@2",
            "content" => "FILE: b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target.attributes.except("id"),
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_move_directory_twice
      Dir.mktmpdir do |dir|
        repository_url = build_move_directory_twice_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        move_changeset = repository.changesets.find_by!(revision: "3")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => original_a_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/rerenamed/a.txt@3",
            "content" => "FILE: a.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          {
            "project_id" => @project.id,
            "source_id" => original_b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/rerenamed/b.txt@3",
            "content" => "FILE: b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target.attributes.except("id"),
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_delete_directory
      Dir.mktmpdir do |dir|
        repository_url = build_delete_directory_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)

        assert_equal([nil, nil], [a_target, b_target])
      end
    end

    def test_copy_directory
      Dir.mktmpdir do |dir|
        repository_url = build_copy_directory_repository(dir)
        repository = Repository::Subversion.create(project: @project,
                                                   url: repository_url)
        repository.fetch_changesets

        assert_not(
          Target
            .where(container_id: repository.id,
                   container_type_id: Type.repository.id)
            .where("title LIKE ?", "/copied/%")
            .exists?
        )
      end
    end

    def test_move_directory_with_deleted_file
      Dir.mktmpdir do |dir|
        repository_url = build_move_directory_with_deleted_file_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets
        move_changeset = repository.changesets.find_by!(revision: "2")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => original_a_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/renamed/a.txt@2",
            "content" => "FILE: a.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          nil,
        ],
        [
          a_target.attributes.except("id"),
          b_target,
        ])
      end
    end

    def test_move_directory_with_modified_file_move_first
      assert_move_directory_with_modified_file([
        "/dir",
        "/renamed",
        "/renamed/b.txt",
      ])
    end

    def test_move_directory_with_modified_file_modify_first
      assert_move_directory_with_modified_file([
        "/renamed/b.txt",
        "/renamed",
        "/dir",
      ])
    end

    def test_replace_directory_with_add
      Dir.mktmpdir do |dir|
        repository_url = build_replace_directory_with_add_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        move_changeset = repository.changesets.find_by!(revision: "2")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        new_change = Change.find_by!(path: "/dir/new.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        new_target = Target.find_by(source_id: new_change.id,
                                    source_type_id: Type.change.id)
        assert_equal([
          nil,
          nil,
          {
            "project_id" => @project.id,
            "source_id" => new_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/dir/new.txt@2",
            "content" => "FILE: new.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target,
          b_target,
          new_target.attributes.except("id"),
        ])
      end
    end

    def test_replace_directory_with_move
      Dir.mktmpdir do |dir|
        repository_url = build_replace_directory_with_move_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        move_changeset = repository.changesets.find_by!(revision: "3")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        original_c_change = Change.find_by!(path: "/other/c.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        c_target = Target.find_by(source_id: original_c_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          nil,
          nil,
          {
            "project_id" => @project.id,
            "source_id" => original_c_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => move_changeset.committed_on,
            "registered_at" => move_changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/dir/c.txt@3",
            "content" => "FILE: c.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target,
          b_target,
          c_target.attributes.except("id"),
        ])
      end
    end

    def test_out_of_sub_path_file
      Dir.mktmpdir do |dir|
        repository_url = build_out_of_sub_path_file_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => "#{repository_url}/dir")
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "2")
        out_of_sub_path_a_change = changeset.filechanges.find_by!(path: "/a.txt")
        b_change = changeset.filechanges.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: out_of_sub_path_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          nil,
          {
            "project_id" => @project.id,
            "source_id" => b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/dir/b.txt@2",
            "content" => "FILE: modified b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target,
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_out_of_sub_path_file_url_with_upper_case_scheme
      Dir.mktmpdir do |dir|
        repository_url = build_out_of_sub_path_file_repository(dir)
        url = "#{repository_url.sub("file://", "FILE://")}/dir"
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => url)
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "2")
        out_of_sub_path_a_change = changeset.filechanges.find_by!(path: "/a.txt")
        b_change = changeset.filechanges.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: out_of_sub_path_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          nil,
          {
            "project_id" => @project.id,
            "source_id" => b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/dir/b.txt@2",
            "content" => "FILE: modified b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target,
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_out_of_sub_path_file_url_with_space
      Dir.mktmpdir do |dir|
        space_dir = File.join(dir, "my repository")
        FileUtils.mkdir_p(space_dir)
        repository_url = build_out_of_sub_path_file_repository(space_dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => "#{repository_url}/dir")
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "2")
        out_of_sub_path_a_change = changeset.filechanges.find_by!(path: "/a.txt")
        b_change = changeset.filechanges.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: out_of_sub_path_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          nil,
          {
            "project_id" => @project.id,
            "source_id" => b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/dir/b.txt@2",
            "content" => "FILE: modified b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target,
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_percent_encoded_file_name
      Dir.mktmpdir do |dir|
        repository_url = build_percent_file_name_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "2")
        change = changeset.filechanges.find_by!(path: "/dir/a%20b.txt")
        target = Target.find_by(source_id: change.id,
                                source_type_id: Type.change.id)
        assert_equal(
          {
            "project_id" => @project.id,
            "source_id" => change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/dir/a%20b.txt@2",
            "content" => "FILE: a%20b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          target.attributes.except("id"),
        )
      end
    end

    def test_copy_outside_directory
      Dir.mktmpdir do |dir|
        repository_url = build_copy_directory_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => "#{repository_url}/copied")
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "2")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => original_a_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/copied/a.txt@2",
            "content" => "FILE: a.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          {
            "project_id" => @project.id,
            "source_id" => original_b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/copied/b.txt@2",
            "content" => "FILE: b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target.attributes.except("id"),
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_move_outside_directory
      Dir.mktmpdir do |dir|
        repository_url = build_move_directory_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => "#{repository_url}/renamed")
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "2")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => original_a_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/renamed/a.txt@2",
            "content" => "FILE: a.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          {
            "project_id" => @project.id,
            "source_id" => original_b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/renamed/b.txt@2",
            "content" => "FILE: b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target.attributes.except("id"),
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_copy_outside_directory_twice
      Dir.mktmpdir do |dir|
        repository_url = build_copy_directory_twice_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => "#{repository_url}/recopied")
        repository.fetch_changesets

        changeset = repository.changesets.find_by!(revision: "3")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        b_target = Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => original_a_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/recopied/a.txt@3",
            "content" => "FILE: a.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
          {
            "project_id" => @project.id,
            "source_id" => original_b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/recopied/b.txt@3",
            "content" => "FILE: b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        [
          a_target.attributes.except("id"),
          b_target.attributes.except("id"),
        ])
      end
    end

    def test_copy_outside_directory_and_change_files
      Dir.mktmpdir do |dir|
        repository_url = build_copy_directory_and_change_files_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => "#{repository_url}/copied")
        repository.fetch_changesets
        # Synchronize processes the change of the copy again.
        copy_change = Change.find_by!(path: "/copied")
        ChangeMapper.redmine_mapper(copy_change).upsert_fts_target

        changeset = repository.changesets.find_by!(revision: "3")
        b_change = changeset.filechanges.find_by!(path: "/copied/b.txt")
        targets = Target.where(container_id: repository.id,
                               container_type_id: Type.repository.id)
        assert_equal([
          {
            "project_id" => @project.id,
            "source_id" => b_change.id,
            "source_type_id" => Type.change.id,
            "last_modified_at" => changeset.committed_on,
            "registered_at" => changeset.committed_on,
            "container_id" => repository.id,
            "container_type_id" => Type.repository.id,
            "title" => "/copied/b.txt@3",
            "content" => "FILE: modified b.txt\n",
            "custom_field_id" => null_number,
            "is_private" => null_boolean,
            "is_container_private" => null_boolean,
            "tag_ids" => [Tag.extension("txt").id],
          },
        ],
        targets.collect {|target| target.attributes.except("id")})
      end
    end

    private
    # `UpsertTargetJob`s for the changes in the same commit may be
    # performed in any order.
    # So we process them in the order of `upsert_order`.
    def assert_move_directory_with_modified_file(upsert_order)
      Dir.mktmpdir do |dir|
        repository_url = build_move_directory_with_modified_file_repository(dir)
        repository = Repository::Subversion.create(:project => @project,
                                                   :url => repository_url)
        repository.fetch_changesets

        move_changeset = repository.changesets.find_by!(revision: "2")
        original_a_change = Change.find_by!(path: "/dir/a.txt")
        original_b_change = Change.find_by!(path: "/dir/b.txt")
        modified_b_change = Change.find_by!(path: "/renamed/b.txt")

        # Upsert the changes in the given order.
        Target.destroy_all
        changes = [
          original_a_change,
          original_b_change,
        ]
        changes += upsert_order.collect do |path|
          move_changeset.filechanges.find_by!(path: path)
        end
        changes.each do |change|
          ChangeMapper.redmine_mapper(change).upsert_fts_target
        end
        assert_nil(Target.find_by(source_id: original_b_change.id,
                                  source_type_id: Type.change.id))
        runner = BatchRunner.new
        runner.synchronize_repositories(project: @project)
        runner.reload_fts_targets(project: @project)

        a_target = Target.find_by(source_id: original_a_change.id,
                                  source_type_id: Type.change.id)
        new_b_target = Target.find_by(source_id: modified_b_change.id,
                                      source_type_id: Type.change.id)
        old_b_target = Target.find_by(source_id: original_b_change.id,
                                      source_type_id: Type.change.id)
        assert_equal(
          [
            {
              "project_id" => @project.id,
              "source_id" => original_a_change.id,
              "source_type_id" => Type.change.id,
              "last_modified_at" => move_changeset.committed_on,
              "registered_at" => move_changeset.committed_on,
              "container_id" => repository.id,
              "container_type_id" => Type.repository.id,
              "title" => "/renamed/a.txt@2",
              "content" => "FILE: a.txt\n",
              "custom_field_id" => null_number,
              "is_private" => null_boolean,
              "is_container_private" => null_boolean,
              "tag_ids" => [Tag.extension("txt").id],
            },
            {
              "project_id" => @project.id,
              "source_id" => modified_b_change.id,
              "source_type_id" => Type.change.id,
              "last_modified_at" => move_changeset.committed_on,
              "registered_at" => move_changeset.committed_on,
              "container_id" => repository.id,
              "container_type_id" => Type.repository.id,
              "title" => "/renamed/b.txt@2",
              "content" => "FILE: modified b.txt\n",
              "custom_field_id" => null_number,
              "is_private" => null_boolean,
              "is_container_private" => null_boolean,
              "tag_ids" => [Tag.extension("txt").id],
            },
            nil,
          ],
          [
            a_target.attributes.except("id"),
            new_b_target.attributes.except("id"),
            old_b_target,
          ]
        )
      end
    end
  end

  class ChangeSubversionJobTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def queue_adapter_for_test
      ActiveJob::QueueAdapters::TestAdapter.new
    end

    def test_retry_on_serialization_failure
      url = self.class.subversion_repository_url
      repository = Repository::Subversion.create(:project => Project.find(3),
                                                 :url => url)
      repository.fetch_changesets
      change = Change.find_by!(path: "/subversion_test/.project")
      Target.any_instance.stubs(:save!).raises(ActiveRecord::SerializationFailure)
      assert_enqueued_with(job: UpsertTargetJob,
                           args: [ChangeMapper.name, change.id]) do
        UpsertTargetJob.perform_now(ChangeMapper.name, change.id)
      end
    end
  end
end
