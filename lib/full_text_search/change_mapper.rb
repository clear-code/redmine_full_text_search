module FullTextSearch
  class ChangeMapper < Mapper
    class << self
      def redmine_mapper_class
        RedmineChangeMapper
      end

      def fts_mapper_class
        FtsChangeMapper
      end
    end
  end
  resolver.register(Change, ChangeMapper)

  class RedmineChangeMapper < RedmineMapper
    class << self
      def with_project(redmine_class)
        redmine_class.joins(changeset: {repository: :project})
      end

      def not_mapped(redmine_class, options={})
        source_ids =
          redmine_class
            .joins(:changeset)
            .group("changesets.repository_id, changes.path")
            .select("MAX(changes.id) as id")
        super.where(action: ["A", "M", "R"],
                    id: source_ids)
      end

      def find_fts_targets_by_path(repository, path, descendants: false)
        escaped_path = Target.sanitize_sql_like(path)
        # Exclude `@%@%` so that `file.txt@<revision>` doesn't match `file.txt@2026`
        # when both `file.txt` and `file.txt@2026` exist.
        condition = "title LIKE ? AND title NOT LIKE ?"
        values = ["#{escaped_path}@%", "#{escaped_path}@%@%"]
        if descendants
          # Also match descendants, to support cases where `path` is a directory.
          condition = "(#{condition}) OR title LIKE ?"
          values << "#{escaped_path}/%"
        end

        Target
          .joins(<<-JOIN)
JOIN changes
  ON source_type_id = #{Type.change.id} AND
     source_id = changes.id
JOIN changesets
  ON changes.changeset_id = changesets.id
JOIN repositories
  ON changesets.repository_id = repositories.id
          JOIN
          .where(repositories: {id: repository.id})
          .where(condition, *values)
      end
    end

    def upsert_fts_target(options={})
      changeset = @record.changeset
      return if changeset.nil?
      repository = changeset.repository
      return if repository.nil?

      case @record.action
      when "A", "M", "R"
        entry = RepositoryEntry.new(repository,
                                    @record.path,
                                    changeset.identifier)
        if entry.directory?
          if @record.action == "R" and not options[:replay]
            # `R dir` is used when executing commands such as `rm -rf dir; cp -R from dir`.
            # In this case, `D dir` is not inserted.
            # Also, as the command examples show, the old `dir` and the new `dir` are completely different.
            # Therefore, first delete the records in the old `dir`.
            #
            # If delete is executed in `replay`, it may delete files added after this commit.
            # Therefore, `replay` does not perform the delete.
            find_old_fts_targets(descendants: true).destroy_all
          end

          return unless @record.from_path

          if RepositoryEntry.out_of_sub_path?(repository, @record.from_path)
            # Files out of the sub path aren't search targets, so they don't have `fts_target`.
            # We register the files in the directory here.
            upsert_fts_targets_for_outside_directory(repository,
                                                     changeset,
                                                     options)
            return
          end

          # NOTE: We currently don't support copy, for the following reasons:
          # * It seems unlikely that someone would commit the exact same files with only a copy.
          # * It's hard to support given the data structure.
          return unless directory_move_source?

          upsert_fts_targets_for_moved_directory(repository, changeset)
          return
        end
        return unless entry.file?
        return if find_newer_fts_targets.exists?
        # `@record` is processed again by synchronize even if the file is
        # already deleted in later revisions. We skip such a file.
        return if parent_directory_deleted_later?(repository, changeset, @record.path)

        fts_target = nil
        current_fts_target = find_fts_target
        if current_fts_target.persisted?
          # If `fts_target` of this change already exists,
          # we use it to avoid registering the same path twice.
          fts_target = current_fts_target
        elsif @record.from_path
          from_change =
            Change
              .joins(changeset: :repository)
              .find_by(repositories: {id: repository.id},
                       changesets: {revision: @record.from_revision},
                       path: @record.from_path)
          if from_change
            fts_target = Target.find_by(source_id: from_change.id,
                                        source_type_id: Type[from_change].id,
                                        title: from_change)
          end
        end
        fts_target ||= find_old_fts_targets.first
        fts_target ||= current_fts_target
        fts_target.title = target_title
        fts_target.source_id = @record.id
        fts_target.source_type_id = Type[@record.class].id
        fts_target.container_id = repository.id
        fts_target.container_type_id = Type.repository.id
        fts_target.project_id = repository.project_id
        fts_target.last_modified_at = changeset.committed_on
        fts_target.registered_at = changeset.committed_on
        fts_target.tag_ids = extract_tag_ids_from_path(@record.path)
        if fts_target.changed?
          # Since the purpose of `replay` is to update the title when performing directory operations,
          # it does not update the content.
          prepare_text_extraction(fts_target) unless options[:replay]
          fts_target.save!
          extract_content(fts_target, options) unless options[:replay]
        end
      when "D"
        # For Subversion:
        # When moving a directory, Changes are inserted in the form `D from_dir`, `A to_dir`.
        # At that time, since we reuse the file level fts_target data from before the move,
        # we do not delete it.
        return if directory_move_destination?

        # In the case of `D`, `entry.{file?,directory?}` is `nil` and cannot be used.
        # Therefore, we use `descendants: true`, which can find targets in both file
        # and directory.
        find_old_fts_targets(descendants: true).destroy_all
      end
    end

    def upsert_fts_target_for_outside_file(path, changeset, options={})
      fts_target = find_fts_target
      return if fts_target.persisted?

      repository = changeset.repository
      fts_target.title = "#{path}@#{changeset.identifier}"
      fts_target.container_id = repository.id
      fts_target.container_type_id = Type.repository.id
      fts_target.project_id = repository.project_id
      fts_target.last_modified_at = changeset.committed_on
      fts_target.registered_at = changeset.committed_on
      fts_target.tag_ids = extract_tag_ids_from_path(path)
      prepare_text_extraction(fts_target)
      fts_target.save!
      extract_content(fts_target, options)
    end

    def extract_text(retryable: false)
      changeset = @record.changeset
      repository = changeset.repository
      return if repository.nil?

      fts_target = find_fts_target
      return unless fts_target.persisted?

      # `fts_target.title` has the latest path, so we use it instead of `@record.path`.
      # See `upsert_fts_target_for_moved_file` and `upsert_fts_target_for_outside_file`.
      path, _, identifier = fts_target.title.rpartition("@")
      entry = RepositoryEntry.new(repository, path, identifier)
      return unless entry.file?

      # TODO: Check property for content type
      content_type = nil
      metadata = [
        ["path", path],
        # ["content-type", content_type],
      ]
      content = run_text_extractor(fts_target,
                                   metadata,
                                   retryable: retryable) do |extractor|
        entry.cat do |input|
          extractor.extract(Pathname(path),
                            input,
                            content_type)
        end
      end
      set_extracted_content(fts_target, content)
      fts_target.save!
    end

    private
    def target_title
      "#{@record.path}@#{@record.changeset.identifier}"
    end

    def directory_move_source?
      # In the case of `move`, there is a `D` that pairs with `A`.
      # This method checks whether such a `D` exists.
      Change
        .where(changeset_id: @record.changeset_id,
               action: "D",
               path: @record.from_path)
        .exists?
    end

    def directory_move_destination?
      change = Change
        .where(changeset_id: @record.changeset_id,
               action: ["A", "R"],
               from_path: @record.path)
        .first
      return false unless change
      entry = RepositoryEntry.new(change.changeset.repository,
                                  change.path,
                                  change.changeset.identifier)
      entry.directory?
    end

    def find_fts_targets(path: nil, descendants: false)
      self.class.find_fts_targets_by_path(@record.changeset.repository,
                                          path || @record.path,
                                          descendants: descendants)
    end

    def find_old_fts_targets(path: nil, descendants: false)
      find_fts_targets(path: path, descendants: descendants)
        .where(changesets: {id: -Float::INFINITY...@record.changeset_id})
    end

    def find_newer_fts_targets
      find_fts_targets
        .where(changesets: {id: (@record.changeset_id + 1)..Float::INFINITY})
    end

    def find_later_changes(repository, changeset, path)
      # Changes of the file in the changeset or later.
      Change
        .joins(:changeset)
        .where(changesets: {
            repository_id: repository.id,
            id: changeset.id..Float::INFINITY,
          },
          path: path)
    end

    def find_previous_change(repository, path)
      Change
        .joins(changeset: :repository)
        .where(repositories: {id: repository.id},
               changesets: {id: -Float::INFINITY...@record.changeset_id},
               path: path)
        .order("changesets.id")
        .last
    end

    def find_original_change(repository, path, changeset_id)
      changes =
        Change
          .joins(:changeset)
          .where(changesets: {
                   repository_id: repository.id,
                   id: -Float::INFINITY...changeset_id,
                 })

      # If a directory is copied or moved, only the change of the directory is recorded.
      # So we also check parent directories.
      paths = [path]
      until paths.last == "/"
        paths << File.dirname(paths.last)
      end
      change =
        changes
          .where(path: path)
          .or(changes.where(path: paths).where.not(from_path: nil))
          .order("changesets.id", :path)
          .last
      return unless change
      # This is the change of the file itself.
      return change if change.path == path

      from_path = change.from_path + path.delete_prefix(change.path)
      find_original_change(repository, from_path, change.changeset_id)
    end

    def parent_directory_deleted_later?(repository, changeset, path)
      parent_paths = Pathname(path).ascend.drop(1).collect(&:to_s)
      deleted_change =
        Change
          .joins(:changeset)
          .where(changesets: {
              repository_id: repository.id,
              id: (changeset.id + 1)..Float::INFINITY,
            },
            path: parent_paths,
            action: ["D", "R"])
          .order("changesets.id")
          .first
      return false unless deleted_change

      # We know that the directory doesn't exist by `deleted_change`.
      # And if there is no move history, it's deleted.
      # If there is `from_path`, we can judge that it's moved.
      moved_change = Change.find_by(changeset_id: deleted_change.changeset_id,
                                    from_path: deleted_change.path)
      return true unless moved_change

      # The file may be changed or deleted after the move.
      moved_changeset = deleted_change.changeset
      moved_path = moved_change.path + path.delete_prefix(deleted_change.path)
      return true if moved_path == path
      return true if find_later_changes(repository, moved_changeset, moved_path).exists?

      # There is no change of the file in the moved path.
      # So we check changes of its parent directories in the same way.
      parent_directory_deleted_later?(repository, moved_changeset, moved_path)
    end

    def each_entries(repository, path, identifier, &block)
      entries = repository.scm.entries(repository.relative_path(path), identifier)
      return unless entries

      entries.each do |entry|
        entry_path = "#{path}/#{entry.name}"
        if entry.is_dir?
          each_entries(repository, entry_path, identifier, &block)
        else
          yield entry_path
        end
      end
    end

    def upsert_fts_targets_for_moved_directory(repository, changeset)
      # Since the file may have been deleted from the new path after being moved,
      # we'll process it based on `from_path`.
      each_entries(repository, @record.from_path, @record.from_revision) do |from_path|
        relative_path = from_path.delete_prefix(@record.from_path)
        new_path = @record.path + relative_path
        upsert_fts_target_for_moved_file(repository, changeset, new_path, from_path)
      end
    end

    def upsert_fts_target_for_moved_file(repository, changeset, new_path, from_path)
      # If `change` in `path` is a directory, there are no `change` operations on files.
      # Therefore, link the `change` from the previous version of the target file to `fts_target`.
      from_change = find_previous_change(repository, from_path)
      fts_target =
        if from_change
          Target.find_by(source_id: from_change.id,
                         source_type_id: Type[from_change].id)
        end
      fts_target ||= find_old_fts_targets(path: from_path).first
      return unless fts_target

      unless RepositoryEntry.new(repository, new_path, changeset.identifier).file?
        # Since it was deleted from the directory after the move, delete it.
        fts_target.destroy
        return
      end

      same_changeset_fts_targets =
        find_fts_targets(path: new_path)
          .where(changesets: {id: @record.changeset_id})
          .where.not(id: fts_target.id)
      if same_changeset_fts_targets.exists?
        # A directory may be moved and a file under it may be changed in the same commit.
        # We can't know which is upserted first.
        #
        # If the file is upserted first, it already has its `fts_target`.
        # So we don't need to move the old `fts_target` here. We destroy it instead.
        fts_target.destroy
        return
      end

      fts_target.title = "#{new_path}@#{changeset.identifier}"
      fts_target.container_id = repository.id
      fts_target.container_type_id = Type.repository.id
      fts_target.project_id = repository.project_id
      fts_target.last_modified_at = changeset.committed_on
      fts_target.registered_at = changeset.committed_on
      # Keep the text extraction tags. Otherwise a move that happens while
      # the extraction is still pending would drop `text_extraction_yet`
      # and the target would stay without its content forever.
      fts_target.tag_ids =
        extract_tag_ids_from_path(new_path) +
        (fts_target.tag_ids & Tag.text_extraction_ids)

      # Since the file's content should be the same, we don't re-fetch it
      fts_target.save!
    end

    def upsert_fts_targets_for_outside_directory(repository, changeset, options)
      # `from_path` is out of the sub path, so we use `path`.
      each_entries(repository, @record.path, changeset.identifier) do |path|
        # This change may be processed again by synchronize. We check that the file isn't
        # changed after this change so that only the latest state is registered.
        next if find_later_changes(repository, changeset, path).exists?
        next if parent_directory_deleted_later?(repository, changeset, path)

        # Redmine has changes from the repository root even if a sub path is registered.
        # We use the change of `from_path` as the source of `fts_target`.
        from_path = @record.from_path + path.delete_prefix(@record.path)
        from_change = find_original_change(repository, from_path, @record.changeset_id)
        next unless from_change
        mapper = @mapper.redmine_mapper(from_change)
        mapper.upsert_fts_target_for_outside_file(path, changeset, options)
      end
    end
  end

  class FtsChangeMapper < FtsMapper
    class PathResolver
      include ApplicationHelper

      def initialize(repository, path)
        @repository = repository
        @path = path
      end

      def resolve
        to_path_param(@repository.relative_path(@path))
      end
    end

    def title_prefix
      change = redmine_record
      repository = change.changeset.repository
      if repository.identifier.blank?
        ""
      else
        "#{repository.identifier}:"
      end
    end

    def type
      "file"
    end

    def url
      repository = redmine_record.changeset.repository
      path, separator, revision = @record.title.rpartition("@")
      {
        controller: "repositories",
        action: "entry",
        id: @record.project_id,
        repository_id: repository.identifier_param,
        rev: revision,
        path: PathResolver.new(repository, path).resolve,
      }
    end
  end
end
