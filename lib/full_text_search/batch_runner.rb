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
          source_record = target.source_record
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

    def extract_text(ids: nil)
      attachments = Target.where(source_type_id: Type.attachment.id)
      attachments = attachments.where(id: ids) if ids
      bar = create_progress_bar("Extract",
                                total: attachments.count)
      attachments.find_each do |record|
        record.mapper.redmine_mapper.extract_text
        bar.advance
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
        bar.iterate(new_redmine_records.pluck(:id).each) do |record_id|
          if options.upsert == :later
            UpsertTargetJob
              .set(priority: UpsertTargetJob.priority + SYNCHRONIZE_PRIORITY_OFFSET)
              .perform_later(mapper_class.name, record_id)
          else
            record = redmine_class.find(record_id)
            mapper = mapper_class.redmine_mapper(record)
            mapper.upsert_fts_target(extract_text: options.extract_text,
                                     extract_text_priority_offset: SYNCHRONIZE_PRIORITY_OFFSET)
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
          mapper = mapper_class.redmine_mapper(record.source_record)
          mapper.upsert_fts_target(extract_text: options.extract_text,
                                   extract_text_priority_offset: SYNCHRONIZE_PRIORITY_OFFSET)
        end
        bar.finish
      end

      all_bar.finish
    end

    def synchronize_repositories_internal(options)
      projects =
        if options.project
          [options.project]
        else
          Project.preload(:repositories).to_a
        end
      repositories = projects.flat_map { |p| p.repositories.to_a }
      return if repositories.empty?

      n_workers = [[ENV.fetch("FTS_REPO_PARALLEL", "1").to_i, 1].max, 20].min
      n_workers = [n_workers, repositories.size].min
      if options.upsert == :later || !Redmine::Database.postgresql? || n_workers <= 1
        repositories.each do |repository|
          if options.upsert != :later && Redmine::Database.postgresql? &&
             repository.scm.respond_to?(:each_head_file_slice)
            synchronize_repository_head_streaming(repository, options)
          else
            synchronize_repository_internal(repository, options)
          end
        end
        return
      end

      cs_counts = Changeset.where(repository_id: repositories.map(&:id)).group(:repository_id).count
      sorted_repo_ids = repositories.sort_by { |r| -(cs_counts[r.id] || 0) }.map(&:id)
      db_cfg = ActiveRecord::Base.connection_db_config
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      work_rd, work_wr = IO.pipe
      sorted_repo_ids.each { |rid| work_wr.write(format("%11d\n", rid)) }
      work_wr.close
      pids = Array.new(n_workers) do
        Process.fork do
          ActiveRecord::Base.establish_connection(db_cfg)
          while (buf = work_rd.read(12)) && buf.bytesize == 12
            repo = Repository.includes(:project).find(buf.strip.to_i)
            synchronize_repository_head_streaming(repo, options)
          end
          exit!(0)
        end
      end
      work_rd.close
      pids.each { |pid| Process.waitpid2(pid) }
      ActiveRecord::Base.establish_connection(db_cfg)
    end

    def synchronize_repository_head_streaming(repository, options)
      unless repository.is_a?(Repository::Subversion)
        return synchronize_repository_internal(repository, options)
      end
      change_type_id = Type.change.id
      repo_type_id = Type.repository.id
      yet_id = Tag.text_extraction_yet.id
      existing_by_source = {}
      Target.where(source_type_id: change_type_id,
                   container_type_id: repo_type_id,
                   container_id: repository.id)
            .pluck(:id, :source_id, :title).each do |tid, sid, title|
        existing_by_source[sid] = [tid, title]
      end

      ops_by_dir = Hash.new { |h, k| h[k] = [] }
      max_op_rev = 0
      Change.joins(:changeset)
            .where(changesets: {repository_id: repository.id},
                   action: ["A", "R"])
            .where.not(from_path: nil)
            .order("changesets.id DESC, changes.id DESC")
            .pluck("changesets.revision", "changes.path", "changes.from_path",
                   "changes.from_revision", "changesets.committed_on", "changes.id")
            .each do |rev_s, p, fp, frev_s, con, cid|
        ri = rev_s.to_i
        next if ri <= 0
        max_op_rev = ri if ri > max_op_rev
        p_clean = p.to_s.sub(%r{/+\z}, "")
        fp_clean = fp.to_s.sub(%r{/+\z}, "")
        next if p_clean.empty? || fp_clean.empty?
        ops_by_dir[p_clean] << [ri, rev_s.to_s, p_clean, fp_clean, frev_s.to_i, con, cid]
      end

      new_rows = []
      title_updates = []
      repository.scm.each_head_file_slice(nil, batch_size: 2000) do |batch_pairs|
        revs = batch_pairs.map(&:last).uniq
        paths = batch_pairs.map(&:first).uniq
        direct_map = {}
        Change.joins(:changeset)
              .where(changesets: {repository_id: repository.id, revision: revs},
                     path: paths)
              .pluck("changesets.revision", "changes.path", "changes.id", "changesets.committed_on")
              .each do |rev_s, cpath, cid, con|
          prev = direct_map[[rev_s.to_s, cpath]]
          direct_map[[rev_s.to_s, cpath]] = [cid, con] if prev.nil? || cid > prev[0]
        end

        unresolved = []
        resolved_items = []
        batch_pairs.each do |head_path, last_rev_s|
          if (hit = direct_map[[last_rev_s, head_path]])
            resolved_items << [head_path, last_rev_s, hit[0], hit[1]]
          elsif (tr = trace_ops_by_ancestor(head_path, last_rev_s.to_i, ops_by_dir, max_op_rev))
            unresolved << [head_path, last_rev_s, tr[0], tr[2], tr[3]]
          end
        end

        if unresolved.any?
          orig_paths = unresolved.map { |u| u[2] }.uniq
          orig_revs = unresolved.map { |u| u[1] }.uniq
          orig_map = {}
          Change.joins(:changeset)
                .where(changesets: {repository_id: repository.id, revision: orig_revs},
                       path: orig_paths)
                .pluck("changesets.revision", "changes.path", "changes.id")
                .each { |rs, cp, cid| orig_map[[rs.to_s, cp]] = cid }
          unresolved.each do |head_path, last_rev_s, orig_path, move_rev_s, move_con|
            if (cid = orig_map[[last_rev_s, orig_path]])
              resolved_items << [head_path, move_rev_s, cid, move_con]
            end
          end
        end

        resolved_items.each do |head_path, title_rev_s, cid, con|
          desired_title = "#{head_path}@#{title_rev_s}"
          if (ex = existing_by_source.delete(cid))
            title_updates << [ex[0], desired_title, con] if ex[1] != desired_title
          else
            ext = File.extname(head_path).delete_prefix(".")
            t_ids = ext.empty? ? [] : [Tag.extension(ext).id]
            t_ids << yet_id if options.extract_text != :never
            new_rows << {
              "source_id" => cid,
              "source_type_id" => change_type_id,
              "project_id" => repository.project_id,
              "container_id" => repository.id,
              "container_type_id" => repo_type_id,
              "custom_field_id" => nil,
              "is_private" => false,
              "is_container_private" => false,
              "title" => desired_title,
              "content" => "",
              "last_modified_at" => con,
              "registered_at" => con,
              "tag_ids" => t_ids,
            }
          end
        end
      end

      if process_orphan_change_targets?(repository)
        existing_by_source.values.map(&:first).each_slice(500) do |tids|
          Target.where(id: tids).delete_all
        end
      end
      title_updates.each do |ex_id, d_title, con|
        Target.where(id: ex_id).update_all(title: d_title, last_modified_at: con)
      end
      unique_cols = Partition.partitioned? ? [:source_id, :source_type_id, :registered_at] : [:source_id, :source_type_id]
      new_rows.each_slice(500) do |r_slice|
        res = Target.insert_all(r_slice, unique_by: unique_cols, returning: [:id])
        if options.extract_text == :later
          jobs = res.rows.flatten.collect do |tid|
            j = ExtractTextJob.new(tid)
            j.priority = ExtractTextJob.priority + 5
            j
          end
          ActiveJob.perform_all_later(jobs) if jobs.any?
        elsif options.extract_text == :immediate
          r_slice.each do |row|
            chg = Change.find_by(id: row["source_id"])
            ChangeMapper.redmine_mapper(chg).extract_text if chg
          end
        end
      end
    end

    def trace_ops_by_ancestor(start_path, lrev_i, ops_by_dir, max_op_rev)
      return nil if ops_by_dir.empty? || lrev_i >= max_op_rev
      cur = start_path
      upper = Float::INFINITY
      first_rev_i = nil
      first_rev_s = nil
      first_con = nil
      16.times do
        best_op = nil
        pos = cur.index("/", 1)
        while pos
          anc = cur.slice(0, pos)
          if (list = ops_by_dir[anc])
            op = list.find { |x| x[0] <= upper && x[0] > lrev_i }
            if op && (best_op.nil? || op[0] > best_op[0] || (op[0] == best_op[0] && op[6] > best_op[6]))
              best_op = op
            end
          end
          pos = cur.index("/", pos + 1)
        end
        break unless best_op
        first_rev_i ||= best_op[0]
        first_rev_s ||= best_op[1]
        first_con ||= best_op[5]
        p = best_op[2]
        fp = best_op[3]
        cur = (cur == p) ? fp : (fp + cur[p.length..])
        upper = best_op[4] > 0 ? best_op[4] : (best_op[0] - 1)
        break if upper <= lrev_i
      end
      first_rev_s ? [cur, first_rev_i, first_rev_s, first_con] : nil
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

          existing_target_ids.delete(change.id)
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

      def advance
      end

      def finish
      end
    end
  end
end
