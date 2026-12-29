module FullTextSearch
  class BatchRunner
    RELOAD_PRIORITY_OFFSET = 1
    SYNCHRONIZE_PRIORITY_OFFSET = 5

    def initialize(show_progress: false)
      @show_progress = show_progress
    end

    def synchronize(project: nil,
                    type: nil,
                    upsert: nil,
                    extract_text: nil)
      options = Options.new(project, type, upsert, extract_text)
      synchronize_fts_targets_internal(options)
    end

    def synchronize_fts_targets(project: nil,
                                type: nil,
                                upsert: nil,
                                extract_text: nil)
      options = Options.new(project, type, upsert, extract_text)
      synchronize_fts_targets_internal(options)
    end

    def synchronize_repositories(project: nil,
                                 type: nil,
                                 upsert: nil,
                                 extract_text: nil)
      options = Options.new(project, type, upsert, extract_text)
      synchronize_repositories_internal(options)
    end

    def synchronize_similar_issues(project: nil,
                                   type: nil,
                                   upsert: nil,
                                   extract_text: nil)
      options = Options.new(project, type, upsert, extract_text)
      synchronize_similar_issues_internal(options)
    end

    def reload_fts_targets(project: nil,
                           type: nil,
                           upsert: nil,
                           extract_text: nil)
      options = Options.new(project, type, upsert, extract_text)
      if options.project
        targets = Target.where(project_id: options.project.id)
      else
        targets = Target.all
      end
      if options.type
        targets = targets.where(source_type_id: options.type.id)
      end

      bar = create_progress_bar("FullTextSearch::Target",
                                total: targets.count)
      bar.start
      each_target = targets.select(:id, :source_id, :source_type_id).find_each
      resolver = FullTextSearch.resolver
      bar.iterate(each_target) do |target|
        mapper_class = resolver.resolve(Type.find(target.source_type_id).name)
        if options.upsert == :later
          UpsertTargetJob
            .set(priority: UpsertTargetJob.priority + RELOAD_PRIORITY_OFFSET)
            .perform_later(mapper_class.name, target.source_id)
        else
          source_record = mapper_class.redmine_class.find_by(id: target.source_id)
          next unless source_record
          mapper = mapper_class.redmine_mapper(source_record)
          mapper.upsert_fts_target(extract_text: options.extract_text,
                                   extract_text_priority_offset: RELOAD_PRIORITY_OFFSET)
        end
      end
      bar.finish

      # If titles were updated with `move` operation, reloading `Change` will
      # revert the titles to their previous values.
      # Replay the `move` operation and update the `title`.
      return unless options.type.blank? || options.type == Type.change
      if options.upsert == :later
        Rails.logger.warn("[full_text_search][reload] " +
                          "Run `full_text_search:change:replay_directories` " +
                          "once the queued jobs have finished.")
      else
        replay_change_directories_internal(options)
      end
    end

    def replay_change_directories(project: nil)
      options = Options.new(project)
      replay_change_directories_internal(options)
    end

    def extract_text(project: nil, ids: nil, yet_only: false)
      options = Options.new(project)
      targets = Target.where(source_type_id: [Type.attachment.id,
                                              Type.change.id])
      if options.project
        targets = targets.where(project_id: options.project.id)
      end
      targets = targets.where(id: ids) if ids
      targets = targets.tagged(Tag.text_extraction_yet.id) if yet_only
      bar = create_progress_bar("Extract",
                                total: targets.count)
      each_target = targets.select(:id, :source_id, :source_type_id).find_each
      bar.iterate(each_target) do |target|
        mapper_class = FullTextSearch.resolver.resolve(Type.find(target.source_type_id).name)
        source_record = mapper_class.redmine_class.find_by(id: target.source_id)
        next unless source_record
        mapper = mapper_class.redmine_mapper(source_record)
        mapper.extract_content(target, extract_text: :immediate)
      end
      bar.finish
    end

    private
    def synchronize_fts_targets_internal(options)
      all_bar = create_multi_progress_bar("FullTextSearch::Target:All")
      bars = {}

      resolver = FullTextSearch.resolver
      resolver.each do |redmine_class, mapper_class|
        new_redmine_records =
          mapper_class.not_mapped_redmine_records(project: options.project)
        label = "#{redmine_class.name}:New"
        bars[label] =
          create_sub_progress_bar(all_bar,
                                  label,
                                  total: new_redmine_records.count)

        orphan_fts_targets = mapper_class.orphan_fts_targets
        label = "#{redmine_class.name}:Orphan"
        bars[label] =
          create_sub_progress_bar(all_bar,
                                  label,
                                  total: orphan_fts_targets.count)

        outdated_fts_targets = mapper_class.outdated_fts_targets
        label = "#{redmine_class.name}:Outdated"
        bars[label] =
          create_sub_progress_bar(all_bar,
                                  label,
                                  total: outdated_fts_targets.count)
      end

      all_bar.start
      resolver.each do |redmine_class, mapper_class|
        new_redmine_records =
          mapper_class.not_mapped_redmine_records(project: options.project)
        bar = bars["#{redmine_class.name}:New"]
        bar.start
        record_ids = new_redmine_records.pluck(:id)
        if options.upsert == :later
          priority = UpsertTargetJob.priority + SYNCHRONIZE_PRIORITY_OFFSET
          # Jobs are enqueued in bulk if the queue adapter supports it.
          # No reason for 1000.
          record_ids.each_slice(1000) do |sliced_record_ids|
            jobs = sliced_record_ids.collect do |record_id|
              job = UpsertTargetJob.new(mapper_class.name, record_id)
              job.priority = priority
              job
            end
            ActiveJob.perform_all_later(jobs)
            bar.advance(jobs.size)
          end
        else
          bar.iterate(record_ids.each) do |record_id|
            record = redmine_class.find_by(id: record_id)
            next unless record
            mapper = mapper_class.redmine_mapper(record)
            # skip_associations: true
            # Journals, attachments and custom values are synchronized as their own types.
            mapper.upsert_fts_target(extract_text: options.extract_text,
                                     extract_text_priority_offset: SYNCHRONIZE_PRIORITY_OFFSET,
                                     skip_associations: true)
          end
        end
        bar.finish

        orphan_fts_targets = mapper_class.orphan_fts_targets
        bar = bars["#{redmine_class.name}:Orphan"]
        bar.start
        bar.iterate(orphan_fts_targets.find_each) do |record|
          record.destroy
        end
        bar.finish

        outdated_fts_targets =
          mapper_class.outdated_fts_targets
            .select(:id,
                    :source_id,
                    :source_type_id)
        bar = bars["#{redmine_class.name}:Outdated"]
        bar.start
        bar.iterate(outdated_fts_targets.find_each) do |record|
          source_record = redmine_class.find_by(id: record.source_id)
          next unless source_record
          mapper = mapper_class.redmine_mapper(source_record)
          mapper.upsert_fts_target(extract_text: options.extract_text,
                                   extract_text_priority_offset: SYNCHRONIZE_PRIORITY_OFFSET)
        end
        bar.finish
      end

      all_bar.finish
    end

    def synchronize_repositories_internal(options)
      if options.project
        projects = [options.project]
      else
        projects = Project.all
      end

      projects.each do |project|
        project.repositories.each do |repository|
          synchronize_repository_internal(repository, options)
        end
      end
    end

    def synchronize_repository_internal(repository, options)
      label = repository.name

      existing_target_ids = {}
      existing_targets =
        Target
          .where(source_type_id: Type.change.id,
                 container_id: repository.id,
                 container_type_id: Type.repository.id)
      existing_bar = create_progress_bar("#{label}:Existing",
                                         total: existing_targets.count)
      existing_bar.start
      each_existing_target = existing_targets.select(:id, :source_id).find_each
      existing_bar.iterate(each_existing_target) do |target|
        existing_target_ids[target.source_id] = target.id
      end
      existing_bar.finish

      # Source IDs of targets whose text extraction is "yet" or "error".
      # Targets whose text is already extracted don't have these tags.
      need_extraction_source_ids = Set.new
      Tag.text_extraction_ids.each do |tag_id|
        source_ids = existing_targets.tagged(tag_id).pluck(:source_id)
        need_extraction_source_ids.merge(source_ids)
      end

      mapper_class = FullTextSearch::ChangeMapper
      unless repository.project.archived?
        list_bar = create_progress_bar("#{label}:List",
                                       total: 1)
        list_bar.start
        all_file_entries = repository.scm.all_file_entries
        list_bar.advance
        list_bar.finish
        if all_file_entries.nil?
          Rails.logger.warn("[full_text_search][synchronize] " +
                            "Skip a repository because listing files failed: " +
                            "repository_id=#{repository.id}")
          return
        end

        update_bar = create_progress_bar("#{label}:Update",
                                         total: all_file_entries.size)
        update_bar.iterate(all_file_entries.each) do |entry|
          entry_identifier = entry.lastrev.identifier
          change =
            Change
              .joins(:changeset)
              .find_by(changesets: {
                         repository_id: repository.id,
                         revision: entry_identifier,
                       },
                       path: entry.path)
          unless change
            # In some cases, there is no `Change` whose `path` matches `entry.path`.
            # For details, see `change_mapper.rb`.
            # Therefore, we check if the data matching `entry.path` exists in `fts_targets`.
            existing_target =
              RedmineChangeMapper
                .find_fts_targets_by_path(repository, entry.path)
                .order(:last_modified_at)
                .last
            existing_target_ids.delete(existing_target.source_id) if existing_target
            next
          end

          if existing_target_ids.delete(change.id)
            # The file is already registered.
            # We upsert it again only when its text needs to be extracted.
            next unless need_extraction_source_ids.include?(change.id)
          end
          if options.upsert == :later
            UpsertTargetJob
              .set(priority: UpsertTargetJob.priority + SYNCHRONIZE_PRIORITY_OFFSET)
              .perform_later(mapper_class.name, change.id)
          else
            mapper = mapper_class.redmine_mapper(change)
            mapper.upsert_fts_target(extract_text: options.extract_text,
                                     extract_text_priority_offset: SYNCHRONIZE_PRIORITY_OFFSET)
          end
        end
        update_bar.finish
      end

      return unless process_orphan_change_targets?(repository)
      destroy_bar = create_progress_bar("#{label}:Orphan",
                                        total: existing_target_ids.size)
      destroy_bar.iterate(existing_target_ids.each_value) do |target_id|
        Target.find(target_id).destroy
      end
      destroy_bar.finish
    end

    def synchronize_similar_issues_internal(options)
      if options.project
        projects = [options.project]
      else
        projects = Project.all
      end

      all_bar = create_multi_progress_bar("Issues")
      bars = {}
      projects.each do |project|
        label = "Issues:#{project.name}"
        bars[label] = create_sub_progress_bar(all_bar,
                                              label,
                                              total: project.issues.count)
      end
      all_bar.start
      projects.each do |project|
        bar = bars["Issues:#{project.name}"]
        bar.start
        bar.iterate(project.issues.pluck(:id).each) do |issue_id|
          # TODO: Refine
          if options.upsert == :later
            perform_method = :perform_later
          else
            perform_method = :perform_now
          end
          UpdateIssueContentJob
            .set(priority: UpdateIssueContentJob.priority + SYNCHRONIZE_PRIORITY_OFFSET)
            .public_send(perform_method, Issue.name, issue_id, "commit")
        end
        bar.finish
      end
      all_bar.finish
    end

    def replay_change_directories_internal(options)
      # Only Subversion records a change whose path is a directory. For the
      # other SCMs a move is recorded per file, so there is nothing to replay.
      # Since `action=D` is executed with synchronize, it is not targeted here.
      changes =
        Change
          .joins(changeset: :repository)
          .where(repositories: {type: Repository::Subversion.name})
          .where(action: ["A", "R"])
          .where.not(from_path: nil)
      if options.project
        changes =
          changes
            .joins(changeset: {repository: :project})
            .where(projects: {id: options.project.id})
      end

      bar = create_progress_bar("FullTextSearch::Change",
                                total: changes.count)
      bar.start
      # Since updates will not be applied correctly if not executed in the order
      # of the commits, we perform synchronization.
      #
      # Redmine inserts `Change` in commit order.
      # `find_each` processes the records in `id` order.
      bar.iterate(changes.find_each) do |change|
        mapper = ChangeMapper.redmine_mapper(change)
        mapper.upsert_fts_target(replay: true)
      end
      bar.finish
    end

    def process_orphan_change_targets?(repository)
      return true unless repository.supports_revision_graph?
      return true if Target.multiple_column_unique_key_update_is_supported?
      false
    end

    def create_progress_bar(label, *args)
      if @show_progress
        TTY::ProgressBar.new("#{label} #{progress_bar_format}", *args)
      else
        NullProgressBar.new
      end
    end

    def create_multi_progress_bar(label, *args)
      if @show_progress
        TTY::ProgressBar::Multi.new("#{label} #{progress_bar_format}", *args)
      else
        NullProgressBar.new
      end
    end

    def create_sub_progress_bar(bar, label, *args)
      if @show_progress
        bar.register("#{label} #{progress_bar_format}", *args)
      else
        NullProgressBar.new
      end
    end

    def progress_bar_format
      "[:bar] :current/:total(:percent) :eta :rate/s :elapsed"
    end

    class Options < Struct.new(:project,
                               :type,
                               :upsert,
                               :extract_text)
      def project
        raw_project = super
        case raw_project
        when Integer, String
          Project.find(raw_project)
        else
          raw_project
        end
      end

      def type
        raw_type = super
        return nil if raw_type.blank?
        Type[raw_type]
      end

      def upsert
        super || :immediate
      end

      def extract_text
        super || :immediate
      end
    end

    class NullProgressBar
      def iterate(enumerator, &block)
        enumerator.each(&block)
      end

      def start
      end

      def advance(progress=1)
      end

      def finish
      end
    end
  end
end
