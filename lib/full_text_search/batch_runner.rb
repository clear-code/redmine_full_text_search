module FullTextSearch
  class BatchRunner
    RELOAD_PRIORITY_OFFSET = 1
    SYNCHRONIZE_PRIORITY_OFFSET = 5
    SUBTREE_SPLIT_CHANGESETS_THRESHOLD = 5_000
    SUBTREE_CONTAINER_NAMES = %w[trunk branches tags].freeze

    def initialize(show_progress: false,
                   parallel: nil,
                   subtree_split_threshold: SUBTREE_SPLIT_CHANGESETS_THRESHOLD)
      @show_progress = show_progress
      @parallel = resolve_parallel(parallel)
      @subtree_split_threshold = subtree_split_threshold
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
      if repository.is_a?(Repository::Subversion)
        synchronize_subversion_repository_internal(repository, options)
        return
      end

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

    def synchronize_subversion_repository_internal(repository, options)
      label = repository.name
      change_type_id = Type.change.id
      repo_type_id = Type.repository.id

      existing_by_source = {}
      duplicate_target_ids = []
      existing_targets =
        Target
          .where(source_type_id: change_type_id,
                 container_id: repository.id,
                 container_type_id: repo_type_id)
      existing_bar = create_progress_bar("#{label}:Existing",
                                         total: existing_targets.count)
      existing_bar.start
      each_existing_target = existing_targets.select(:id, :source_id, :title).find_each
      existing_bar.iterate(each_existing_target) do |target|
        if existing_by_source.key?(target.source_id)
          duplicate_target_ids << target.id
        else
          existing_by_source[target.source_id] = [target.id, target.title]
        end
      end
      existing_bar.finish

      unless repository.project.archived? || !repository.changesets.exists?
        # Warm up metadata before potential fork
        Type.change
        Type.repository
        Tag.text_extraction_yet
        Tag.text_extraction_error

        use_subtree_split =
          @subtree_split_threshold <= 0 ||
          repository.changesets.count >= @subtree_split_threshold

        direct_files = []
        subtrees = [""]
        if use_subtree_split
          plan = plan_subversion_subtrees(repository)
          if plan.nil?
            Rails.logger.warn("[full_text_search][synchronize] " +
                              "Skip a repository because listing files failed: " +
                              "repository_id=#{repository.id}")
            return
          end
          direct_files = plan[:direct_files]
          subtrees = plan[:subtrees]
        end

        latest_by_path = load_latest_changes_by_path_pg(repository)
        moves_by_dir, max_move_rev = load_subversion_move_ops(repository)
        sub_prefix = repository.scm.respond_to?(:sub_path) ? repository.scm.sub_path.to_s.presence : nil
        copies_by_dir, max_copy_rev =
          if sub_prefix
            load_subversion_copy_ops(repository)
          else
            [nil, 0]
          end

        shared_ctx = {
          repository_id: repository.id,
          project_id: repository.project_id,
          sub_prefix: sub_prefix,
          latest_by_path: latest_by_path,
          moves_by_dir: moves_by_dir,
          max_move_rev: max_move_rev,
          copies_by_dir: copies_by_dir,
          max_copy_rev: max_copy_rev,
          existing_by_source: existing_by_source,
        }

        all_resolved_by_cid = {}
        list_ok = true

        if direct_files.any?
          resolve_subversion_file_pairs_into(all_resolved_by_cid, direct_files, shared_ctx, {}, {})
        end

        if subtrees.any?
          n_workers = [@parallel, subtrees.size].min
          if n_workers > 1
            sub_ok, results_by_idx = run_subversion_subtrees_parallel(repository, subtrees, shared_ctx, n_workers)
            list_ok = sub_ok
            if list_ok
              subtrees.each_index do |s_idx|
                sub_map = results_by_idx[s_idx]
                merge_resolved_subversion_map!(all_resolved_by_cid, sub_map) if sub_map
              end
            end
          else
            move_memo = {}
            copy_memo = {}
            subtrees.each do |sub_dir|
              ok = repository.scm.each_file_entry_slice(sub_dir: sub_dir, batch_size: 2000) do |pair_slice|
                resolve_subversion_file_pairs_into(all_resolved_by_cid, pair_slice, shared_ctx, move_memo, copy_memo)
              end
              unless ok
                list_ok = false
                break
              end
            end
          end
        end

        unless list_ok
          Rails.logger.warn("[full_text_search][synchronize] " +
                            "Skip orphan deletion because listing files failed: " +
                            "repository_id=#{repository.id}")
          return
        end

        apply_resolved_subversion_changes(repository, all_resolved_by_cid, shared_ctx, options)
        all_resolved_by_cid.each_key { |sid| existing_by_source.delete(sid) }
      end

      return unless process_orphan_change_targets?(repository)
      orphan_target_ids = duplicate_target_ids + existing_by_source.values.collect(&:first)
      destroy_bar = create_progress_bar("#{label}:Orphan",
                                        total: orphan_target_ids.size)
      destroy_bar.iterate(orphan_target_ids.each) do |target_id|
        target = Target.find_by(id: target_id)
        target.destroy if target
      end
      destroy_bar.finish
    end

    def plan_subversion_subtrees(repository)
      top = repository.scm.immediate_entries("")
      return nil if top.nil?

      direct_files = top[:files].dup
      subtrees = []
      top[:dirs].each do |dir|
        base = File.basename(dir)
        if SUBTREE_CONTAINER_NAMES.include?(base)
          sub = repository.scm.immediate_entries(dir)
          if sub.nil?
            return nil
          end
          direct_files.concat(sub[:files])
          subtrees.concat(sub[:dirs])
        else
          subtrees << dir
        end
      end
      {direct_files: direct_files, subtrees: subtrees}
    end

    def load_latest_changes_by_path_pg(repository)
      return nil unless Redmine::Database.postgresql?

      conn = Change.connection
      sql = <<~SQL
        SELECT DISTINCT ON (changes.path)
               changes.path,
               changes.action,
               changesets.revision,
               changes.id,
               changesets.committed_on
          FROM changes
          INNER JOIN changesets ON changesets.id = changes.changeset_id
         WHERE changesets.repository_id = #{Integer(repository.id)}
         ORDER BY changes.path, changes.changeset_id DESC, changes.id DESC
      SQL
      result = conn.exec_query(sql)
      latest_by_path = {}
      result.rows.each do |path, action, rev, cid, committed_on|
        next if action == "D"
        latest_by_path[path] = [rev.to_i, rev.to_s, cid.to_i, committed_on]
      end
      latest_by_path
    end

    def load_subversion_move_ops(repository)
      moves_by_dir = {}
      max_move_rev = 0
      Change
        .joins(:changeset)
        .where(changesets: {repository_id: repository.id}, action: ["A", "R"])
        .where.not(from_path: [nil, ""])
        .where("EXISTS (SELECT 1 FROM changes cd WHERE cd.changeset_id = changes.changeset_id AND cd.action = 'D' AND cd.path = changes.from_path)")
        .order("changes.changeset_id DESC, changes.id DESC")
        .pluck("changesets.revision",
               "changes.path",
               "changes.from_path",
               "changes.from_revision",
               "changesets.committed_on")
        .each_with_index do |(rev, path, from_path, from_rev, committed_on), seq|
          ri = rev.to_i
          max_move_rev = ri if ri > max_move_rev
          (moves_by_dir[path] ||= []) << [ri, rev.to_s, path, from_path, from_rev.to_i, committed_on, -seq]
        end
      [moves_by_dir, max_move_rev]
    end

    def load_subversion_copy_ops(repository)
      copies_by_dir = {}
      max_copy_rev = 0
      Change
        .joins(:changeset)
        .where(changesets: {repository_id: repository.id}, action: ["A", "R"])
        .where.not(from_path: [nil, ""])
        .order("changes.changeset_id DESC, changes.id DESC")
        .pluck("changesets.revision",
               "changes.path",
               "changes.from_path",
               "changes.from_revision",
               "changesets.committed_on")
        .each_with_index do |(rev, path, from_path, from_rev, committed_on), seq|
          ri = rev.to_i
          max_copy_rev = ri if ri > max_copy_rev
          (copies_by_dir[path] ||= []) << [ri, rev.to_s, path, from_path, from_rev.to_i, committed_on, -seq]
        end
      [copies_by_dir, max_copy_rev]
    end

    def trace_dir_ops_chain(start_dir, lrev_i, ops_by_dir, max_op_rev, include_self:)
      return nil if ops_by_dir.empty? || lrev_i >= max_op_rev

      cur = start_dir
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
        if include_self && (list = ops_by_dir[cur])
          op = list.find { |x| x[0] <= upper && x[0] > lrev_i }
          if op && (best_op.nil? || op[0] > best_op[0] || (op[0] == best_op[0] && op[6] > best_op[6]))
            best_op = op
          end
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

    def trace_ops_by_ancestor(start_path, lrev_i, ops_by_dir, max_op_rev, include_self: false, memo: nil)
      return nil if ops_by_dir.empty? || lrev_i >= max_op_rev

      if include_self && ops_by_dir.key?(start_path)
        return trace_dir_ops_chain(start_path, lrev_i, ops_by_dir, max_op_rev, include_self: true)
      end

      slash_idx = start_path.rindex("/")
      return nil if slash_idx.nil? || slash_idx <= 0

      parent_dir = start_path.slice(0, slash_idx)
      basename = start_path.slice(slash_idx + 1, start_path.length - slash_idx - 1)

      if memo
        cache_key = [parent_dir, lrev_i]
        cached = memo[cache_key]
        if cached.nil?
          res = trace_dir_ops_chain(parent_dir, lrev_i, ops_by_dir, max_op_rev, include_self: true)
          memo[cache_key] = res || false
          cached = memo[cache_key]
        end
        return nil unless cached
        ["#{cached[0]}/#{basename}", cached[1], cached[2], cached[3]]
      else
        res = trace_dir_ops_chain(parent_dir, lrev_i, ops_by_dir, max_op_rev, include_self: true)
        return nil unless res
        ["#{res[0]}/#{basename}", res[1], res[2], res[3]]
      end
    end

    def fetch_latest_changes_for_paths(repository_id, paths)
      latest_by_path = {}
      return latest_by_path if paths.empty?

      paths.uniq.each_slice(1000) do |path_slice|
        Change
          .joins(:changeset)
          .where(changesets: {repository_id: repository_id}, path: path_slice)
          .order("changes.changeset_id ASC, changes.id ASC")
          .pluck("changes.path",
                 "changes.action",
                 "changesets.revision",
                 "changes.id",
                 "changesets.committed_on")
          .each do |p, act, rev, cid, con|
            if act == "D"
              latest_by_path.delete(p)
            else
              latest_by_path[p] = [rev.to_i, rev.to_s, cid, con]
            end
          end
      end
      latest_by_path
    end

    def merge_resolved_subversion_map!(dst, src)
      src.each do |cid, entry|
        cur = dst[cid]
        if cur.nil? || (!cur[3] && entry[3])
          dst[cid] = entry
        end
      end
    end

    def resolve_subversion_file_pairs_into(resolved_by_cid, pair_slice, shared_ctx, move_memo, copy_memo)
      return if pair_slice.empty?

      latest_all = shared_ctx[:latest_by_path]
      slice_latest =
        if latest_all
          latest_all
        else
          fetch_latest_changes_for_paths(shared_ctx[:repository_id], pair_slice.collect(&:first))
        end

      moves_by_dir = shared_ctx[:moves_by_dir]
      max_move_rev = shared_ctx[:max_move_rev]
      sub_prefix = shared_ctx[:sub_prefix]
      copies_by_dir = shared_ctx[:copies_by_dir]
      max_copy_rev = shared_ctx[:max_copy_rev]

      fallback_moved = []
      fallback_copied = []

      pair_slice.each do |head_path, lrev_s|
        lrev_i = lrev_s.to_i
        dir_rec = slice_latest[head_path]
        traced = trace_ops_by_ancestor(head_path, lrev_i, moves_by_dir, max_move_rev,
                                       include_self: false, memo: move_memo)
        latest_move_rev_i = traced ? traced[1] : nil

        if dir_rec && (latest_move_rev_i.nil? || dir_rec[0] >= latest_move_rev_i) && dir_rec[0] >= lrev_i
          resolved_by_cid[dir_rec[2]] = ["#{head_path}@#{dir_rec[1]}", dir_rec[3], head_path, true]
        elsif traced
          move_rev_i = traced[1]
          src_rec = latest_all ? latest_all[traced[0]] : nil
          if src_rec && src_rec[0] >= lrev_i && src_rec[0] < move_rev_i
            resolved_by_cid[src_rec[2]] ||= ["#{head_path}@#{traced[2]}", traced[3], head_path, false]
          else
            fallback_moved << [head_path, lrev_i, traced[0], traced[2], traced[3]]
          end
        elsif sub_prefix && copies_by_dir
          traced_c = trace_ops_by_ancestor(head_path, lrev_i, copies_by_dir, max_copy_rev,
                                           include_self: true, memo: copy_memo)
          if traced_c && !(traced_c[0] == sub_prefix || traced_c[0].start_with?("#{sub_prefix}/"))
            copy_rev_i = traced_c[1]
            src_rec = latest_all ? latest_all[traced_c[0]] : nil
            if src_rec && src_rec[0] >= lrev_i && src_rec[0] <= copy_rev_i
              resolved_by_cid[src_rec[2]] ||= ["#{head_path}@#{traced_c[2]}", traced_c[3], head_path, false]
            else
              fallback_copied << [head_path, lrev_i, traced_c[0], traced_c[2], traced_c[3]]
            end
          end
        end
      end

      if fallback_moved.any?
        by_src = fetch_changes_history_by_path(shared_ctx[:repository_id], fallback_moved.collect { |x| x[2] })
        fallback_moved.each do |head_path, lrev_i, orig_path, mrev_s, mcon|
          recs = by_src[orig_path]
          next unless recs
          move_rev_i = mrev_s.to_i
          best = recs.find { |r| r[0] >= lrev_i && r[0] < move_rev_i } ||
                 recs.find { |r| r[0] < move_rev_i }
          next unless best
          resolved_by_cid[best[1]] ||= ["#{head_path}@#{mrev_s}", mcon, head_path, false]
        end
      end

      if fallback_copied.any?
        by_src = fetch_changes_history_by_path(shared_ctx[:repository_id], fallback_copied.collect { |x| x[2] })
        fallback_copied.each do |head_path, lrev_i, orig_path, crev_s, ccon|
          recs = by_src[orig_path]
          next unless recs
          copy_rev_i = crev_s.to_i
          best = recs.find { |r| r[0] >= lrev_i && r[0] <= copy_rev_i } ||
                 recs.find { |r| r[0] <= copy_rev_i }
          next unless best
          resolved_by_cid[best[1]] ||= ["#{head_path}@#{crev_s}", ccon, head_path, false]
        end
      end
    end

    def fetch_changes_history_by_path(repository_id, paths)
      by_path = {}
      return by_path if paths.empty?

      paths.uniq.each_slice(1000) do |path_slice|
        Change
          .joins(:changeset)
          .where(changesets: {repository_id: repository_id}, path: path_slice, action: ["A", "M", "R"])
          .order("changes.changeset_id DESC, changes.id DESC")
          .pluck("changes.path", "changesets.revision", "changes.id")
          .each do |p, rev, cid|
            (by_path[p] ||= []) << [rev.to_i, cid]
          end
      end
      by_path
    end

    def apply_resolved_subversion_changes(repository, resolved_by_cid, shared_ctx, options)
      return if resolved_by_cid.empty?

      existing_by_source = shared_ctx[:existing_by_source]
      change_type_id = Type.change.id
      repo_type_id = Type.repository.id
      if options.upsert == :later
        priority = UpsertTargetJob.priority + SYNCHRONIZE_PRIORITY_OFFSET
        to_enqueue = []
        resolved_by_cid.each do |cid, (expected_title, _con, _hpath)|
          ex = existing_by_source[cid]
          next if ex && ex[1] == expected_title
          to_enqueue << cid
        end
        to_enqueue.each_slice(1000) do |cids|
          jobs = cids.collect do |cid|
            job = UpsertTargetJob.new(ChangeMapper.name, cid)
            job.priority = priority
            job
          end
          ActiveJob.perform_all_later(jobs) if jobs.any?
        end
        return
      end

      # :immediate or :later extract_text — delegate to ChangeMapper for exact upstream parity
      to_sync_cids = []
      resolved_by_cid.each do |cid, (expected_title, _con, _hpath)|
        ex = existing_by_source[cid]
        next if ex && ex[1] == expected_title
        to_sync_cids << cid
      end
      to_sync_cids.each_slice(500) do |cid_slice|
        Change.includes(changeset: :repository).where(id: cid_slice).each do |change|
          expected_title, con, = resolved_by_cid[change.id]
          mapper = ChangeMapper.redmine_mapper(change)
          mapper.upsert_fts_target(extract_text: options.extract_text,
                                   extract_text_priority_offset: SYNCHRONIZE_PRIORITY_OFFSET)
          if expected_title && change.path != expected_title.sub(/@[0-9]+\z/, "")
            Target
              .where(source_id: change.id, source_type_id: change_type_id)
              .update_all(title: expected_title, last_modified_at: con)
          end
        end
      end
    end

    def write_subtree_frame(io, obj)
      payload = Marshal.dump(obj)
      io.write([payload.bytesize].pack("N"))
      io.write(payload)
      io.flush
    end

    def run_subversion_subtrees_parallel(repository, subtrees, shared_ctx, n_workers)
      db_cfg = ActiveRecord::Base.connection_db_config
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)

      work_rd, work_wr = IO.pipe
      worker_pipes = Array.new(n_workers) do
        rd, wr = IO.pipe
        rd.binmode
        wr.binmode
        [rd, wr]
      end
      pids = []

      n_workers.times do |w_idx|
        _done_rd, done_wr = worker_pipes[w_idx]
        pid = Process.fork do
          work_wr.close
          worker_pipes.each_with_index do |(r, w), idx|
            r.close
            w.close unless idx == w_idx
          end
          begin
            ActiveRecord::Base.establish_connection(db_cfg)
            repo = Repository.includes(:project).find(shared_ctx[:repository_id])
            move_memo = {}
            copy_memo = {}
            loop do
              buf = +""
              begin
                while buf.bytesize < 12
                  buf << work_rd.sysread(12 - buf.bytesize)
                end
              rescue EOFError
                break
              end
              sub_idx = buf.strip.to_i
              sdir = subtrees[sub_idx]
              next if sdir.nil?

              sub_resolved = {}
              ok = repo.scm.each_file_entry_slice(sub_dir: sdir, batch_size: 2000) do |pair_slice|
                resolve_subversion_file_pairs_into(sub_resolved, pair_slice, shared_ctx, move_memo, copy_memo)
              end
              unless ok
                write_subtree_frame(done_wr, [:fail, sub_idx, sdir])
                exit!(0)
              end
              write_subtree_frame(done_wr, [:ok, sub_idx, sub_resolved])
            end
            exit!(0)
          rescue StandardError => err
            msg = "#{err.class}: #{err.message}".tr("\n", " ")[0, 300]
            write_subtree_frame(done_wr, [:err, msg]) rescue nil
            exit!(1)
          ensure
            done_wr.close rescue nil
            work_rd.close rescue nil
          end
        end
        pids << pid
        done_wr.close
      end
      work_rd.close

      feeder = Thread.new do
        begin
          subtrees.each_index do |idx|
            work_wr.write(format("%11d\n", idx))
          end
        rescue Errno::EPIPE
          nil
        ensure
          work_wr.close rescue nil
        end
      end

      all_ok = true
      worker_err = nil
      results_by_idx = {}
      open_rds = worker_pipes.collect(&:first)
      buffers = open_rds.each_with_object({}) { |io, h| h[io] = "".b }

      until open_rds.empty?
        ready, = IO.select(open_rds)
        ready.each do |io|
          begin
            chunk = io.read_nonblock(262_144)
            buffers[io] << chunk
            while buffers[io].bytesize >= 4
              flen = buffers[io].unpack1("N")
              break if buffers[io].bytesize < 4 + flen
              fbytes = buffers[io].byteslice(4, flen)
              buffers[io] = buffers[io].byteslice(4 + flen, buffers[io].bytesize - 4 - flen) || "".b
              tag, a, b = Marshal.load(fbytes)
              case tag
              when :ok
                results_by_idx[a] = b
              when :fail
                all_ok = false
              when :err
                all_ok = false
                worker_err ||= a
              end
            end
          rescue IO::WaitReadable
            next
          rescue EOFError
            io.close
            open_rds.delete(io)
          end
        end
      end

      feeder.join
      pids.each do |pid|
        _, st = Process.waitpid2(pid)
        unless st.success?
          all_ok = false
          worker_err ||= "Subversion subtree worker exited with status #{st.exitstatus}"
        end
      end
      ActiveRecord::Base.establish_connection(db_cfg)
      raise worker_err if worker_err

      [all_ok, results_by_idx]
    end

    def resolve_parallel(parallel)
      raw = parallel.nil? ? ENV["FTS_REPO_PARALLEL"] : parallel
      val = raw.to_i
      return 1 if val <= 1
      [val, 20].min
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
