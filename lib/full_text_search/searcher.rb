require "groonga/client/response"

module FullTextSearch
  class Searcher
    def initialize(request)
      @request = request
    end

    def search
      arguments = {
        "match_columns" => match_columns.join(" || "),
        "query" => query,
        "query_flags" => "ALLOW_COLUMN|ALLOW_LEADING_NOT|QUERY_NO_SYNTAX_ERROR",
        "filter" => filter,
        "output_columns" => "_id",
        "limit" => "0",
      }
      add_drilldown(arguments,
                    "",
                    "source_type",
                    "keys" => "source_type_id",
                    "limit" => "-1")
      add_drilldown(arguments,
                    "",
                    "container_type",
                    "keys" => "container_type_id",
                    "limit" => "-1")
      if use_slices?
        # These are for counting `files` and `projects`.
        add_slice(arguments,
                  "files",
                  "filter" => files_condition,
                  "limit" => "0")
        add_slice(arguments,
                  "projects",
                  "filter" => projects_condition,
                  "limit" => "0")
      end
      not_search_type_conditions = collect_not_search_type_conditions
      if not_search_type_conditions.empty?
        prefix = ""
      else
        if use_slices?
          prefix = "slices[type_filtered]."
          arguments["#{prefix}filter"] =
            (["all_records()"] + not_search_type_conditions).join(" &! ")
        else
          prefix = ""
          if arguments["filter"]
            arguments["filter"] =
              ([arguments["filter"]] + not_search_type_conditions).join(" &! ")
          end
        end
      end
      stage = Target.dynamic_column_stage
      add_dynamic_column(arguments,
                         prefix,
                         "highlighted_title",
                         "stage" => stage,
                         "type" => "ShortText",
                         "flags" => "COLUMN_SCALAR",
                         "value" => "highlight_html(title)")
      add_dynamic_column(arguments,
                         prefix,
                         "content_snippets",
                         "stage" => stage,
                         "type" => "ShortText",
                         "flags" => "COLUMN_VECTOR",
                         "value" => "snippet_html(content)")
      add_drilldown(arguments,
                    prefix,
                    "tag",
                    "keys" => "tag_ids",
                    "limit" => "-1",
                    "sort_keys" => "-_nsubrecs")
      arguments["#{prefix}output_columns"] = output_columns.join(", ")
      arguments["#{prefix}sort_keys"] = sort_keys.join(", ")
      arguments["#{prefix}offset"] = (@request.offset || 0).to_s
      if @request.have_condition?
        limit = (@request.limit || 10).to_s
      else
        limit = "0"
      end
      arguments["#{prefix}limit"] = limit
      arguments["filter"] = "false" unless arguments["filter"]
      command = Target.build_select_command(arguments)
      response = Target.select(command, semantic: semantic?)
      raise Groonga::Client::Error, response.message unless response.success?
      ResultSet.new(response)
    end

    private
    def semantic?
      false
    end

    def use_slices?
      Target.use_slices?
    end

    def match_columns
      if @request.titles_only?
        ["title"]
      else
        ["title * 100", "scorer_tf_at_most(content, 5)"]
      end
    end

    def query
      return nil if @request.query.blank?
      query = ""
      conditions = []
      begin
        tag_ids = Tag
                    .where(type_id: TagType.identifier.id)
                    .full_text_search(:name, @request.query)
                    .pluck(:id)
        tag_ids.each do |tag_id|
          conditions << "(tag_ids:@#{tag_id})"
        end
      rescue ActiveRecord::StatementInvalid
        # Ignore syntax error for Groonga's query syntax
      end
      conditions << "(#{@request.query})"
      conditions.join(" OR ")
    end

    def fuzzy?
      @request.respond_to?(:fuzzy?) && @request.fuzzy?
    end

    def fuzzy_max_distance_ratio
      Setting.plugin_full_text_search.fuzzy_max_distance_ratio
    end

    def build_condition(operator, conditions)
      conditions = conditions.compact.collect do |condition|
        if condition.is_a?(Array)
          sub_operator, *sub_conditions = condition
          build_condition(sub_operator, sub_conditions)
        else
          condition
        end
      end
      operator = " #{operator} "
      "(#{conditions.join(operator)})"
    end

    def build_project_ids_bypass_condition(project_ids)
      return [] if project_ids.blank?
      ["in_values(project_id, #{project_ids.join(', ')})"]
    end

    def build_tag_ids_bypass_condition(tag_ids)
      if Target.highlight_keyword_extraction_is_broken?
        ["query('tag_ids', '#{tag_ids.join(' ')}')"]
      else
        tag_ids.collect do |tag_id|
          "tag_ids @ #{tag_id}"
        end
      end
    end

    def private_issue_bypass_condition
      user = @request.user
      # Only logged-in users can view private issues.
      return nil unless user.logged?
      # Only relevant when issues are part of the search target.
      return nil unless @request.target_search_types.include?("issues")

      sub_conditions = []
      # In a project, users with the `issues_visibility == "all"` role
      # can view private issues in that project.
      project_ids = @request.all_private_issues_visible_project_ids
      sub_conditions.concat(build_project_ids_bypass_condition(project_ids))

      # The author and the assignee can view private issues.
      tag_ids = [Tag.user(user.id).id]
      tag_ids += user.groups.pluck(:id).collect do |group_id|
        Tag.user_group(group_id).id
      end
      sub_conditions.concat(build_tag_ids_bypass_condition(tag_ids))

      type_conditions = [
        Type.issue.id,
        Type.attachment.id,
        Type.custom_value.id,
      ].collect do |type_id|
        "source_type_id == #{type_id}"
      end
      "(#{type_conditions.join(' || ')}) && " +
        "(#{sub_conditions.join(' || ')})"
    end

    def private_note_bypass_condition
      user = @request.user
      # Only logged-in users can view private notes.
      return nil unless user.logged?
      # Only relevant when issues are part of the search target.
      return nil unless @request.target_search_types.include?("issues")

      sub_conditions = []
      # In a project, users with the `view_private_notes` permission
      # can view private notes in that project.
      project_ids = @request.private_notes_visible_project_ids
      sub_conditions.concat(build_project_ids_bypass_condition(project_ids))

      # The user who wrote a private note can view it.
      sub_conditions.concat(build_tag_ids_bypass_condition([Tag.user(user.id).id]))

      "source_type_id == #{Type.journal.id} && " +
        "(#{sub_conditions.join(' || ')})"
    end

    def private_container_bypass_condition
      # The condition built here is whether the user can view the issue.
      # `tag_ids` of a journal have the ID of the author of the journal,
      # not the author of its issue.
      # If we used it to check the author as the other bypass conditions do,
      # we wouldn't get the expected result. So we don't use `tag_ids` here.
      #
      # TODO:
      # Add the tags of the author and the assignee of the container to the
      # journals so that they can find the journals in their private issues.

      # Only logged-in users can view private issues.
      return nil unless @request.user.logged?
      # Only relevant when issues are part of the search target.
      return nil unless @request.target_search_types.include?("issues")

      # In a project, users with the `issues_visibility == "all"` role
      # can view private issues in that project.
      project_ids = @request.all_private_issues_visible_project_ids
      conditions = build_project_ids_bypass_condition(project_ids)
      return nil if conditions.empty?

      "container_type_id == #{Type.issue.id} && " +
        "(#{conditions.join(' || ')})"
    end

    def projects_condition
      # `projects` don't include `files`. So we exclude attachments.
      project_type_id = Type.project.id
      "(source_type_id == #{project_type_id} || " +
        "(container_type_id == #{project_type_id} && " +
        "source_type_id != #{Type.attachment.id}))"
    end

    def own_issue_condition(project_ids)
      own_issue_ids = @request.own_issue_ids(project_ids).join(", ")
      return "false" if own_issue_ids.empty?

      issue_type_id = Type.issue.id
      "(source_type_id == #{issue_type_id} && " +
        "in_values(source_id, #{own_issue_ids})) || " +
        "(container_type_id == #{issue_type_id} && " +
        "in_values(container_id, #{own_issue_ids}))"
    end

    def invisible_issue_condition
      project_ids =
        @request.only_own_issues_visible_project_ids & @request.target_project_ids
      return nil if project_ids.empty?

      issue_type_id = Type.issue.id
      "(in_values(project_id, #{project_ids.join(', ')}) && " +
        "(source_type_id == #{issue_type_id} || " +
        "container_type_id == #{issue_type_id}) && " +
        "!(#{own_issue_condition(project_ids)}))"
    end

    def invisible_tracker_condition(for_private)
      project_ids =
        @request.invisible_tracker_project_ids(for_private) &
        @request.target_project_ids
      return nil if project_ids.empty?

      visible_conditions = [own_issue_condition(project_ids)]
      Tracker.all.each do |tracker|
        # Collect projects where each tracker is visible and build conditions.
        ids = @request.tracker_visible_project_ids(tracker, for_private) & project_ids
        next if ids.empty?
        tag_condition =
          build_tag_ids_bypass_condition([Tag.tracker(tracker.id).id]).first
        visible_conditions <<
          "(in_values(project_id, #{ids.join(', ')}) && #{tag_condition})"
      end

      # Issues that do not match the visible conditions are invisible.
      issue_type_id = Type.issue.id
      condition =
        "in_values(project_id, #{project_ids.join(', ')}) && " +
        "(source_type_id == #{issue_type_id} || " +
        "container_type_id == #{issue_type_id}) && " +
        "!(#{visible_conditions.join(' || ')})"

      if for_private
        # The following condition matches only data related to private issues.
        # By adding it to `condition` (data of invisible trackers),
        # only data related to private issues of invisible trackers is excluded.
        condition +=
          " && ((is_private == true && " +
          "source_type_id != #{Type.journal.id}) || " +
          "is_container_private == true)"
      end
      "(#{condition})"
    end

    def invisible_custom_field_condition
      user = @request.user
      # Administrators can view all custom fields.
      return nil if user.admin?
      custom_fields = CustomField
                        .where(searchable: true, visible: false)
                        .includes(:roles)
      return nil if custom_fields.empty?

      project_ids_by_role_id = {}
      if user.logged?
        # Collect project IDs for each role that the user has.
        Member
          .where(user_id: user.id)
          .joins(:member_roles)
          .pluck("#{MemberRole.table_name}.role_id", :project_id)
          .each do |role_id, project_id|
            if project_ids_by_role_id[role_id]
              project_ids_by_role_id[role_id] << project_id
            else
              project_ids_by_role_id[role_id] = [project_id]
            end
          end
      end

      target_project_ids = @request.target_project_ids
      invisible_custom_field_ids = []
      conditions = []
      custom_fields.each do |custom_field|
        # The IDs of the projects where the user can view the custom field.
        visible_project_ids = custom_field.roles.flat_map do |role|
          project_ids_by_role_id[role.id] || []
        end
        visible_project_ids = visible_project_ids.uniq & target_project_ids

        if visible_project_ids.empty?
          invisible_custom_field_ids << custom_field.id
        else
          conditions <<
            "(custom_field_id == #{custom_field.id} && " +
            "!in_values(project_id, #{visible_project_ids.join(', ')}))"
        end
      end
      if invisible_custom_field_ids.present?
        conditions <<
          "in_values(custom_field_id, " +
          "#{invisible_custom_field_ids.join(', ')})"
      end
      "(#{conditions.join(' || ')})"
    end

    def files_condition
      # `files` are attachments of projects and versions.
      # They are in the `Files` tab.
      container_type_conditions = [
        Type.project.id,
        Type.version.id,
      ].collect do |type_id|
        "container_type_id == #{type_id}"
      end
      "(source_type_id == #{Type.attachment.id} && " +
        "(#{container_type_conditions.join(' || ')}))"
    end

    def filter
      project_ids = @request.target_project_ids
      return nil if project_ids.empty?

      conditions = []
      conditions << "in_values(project_id, #{project_ids.join(', ')})"
      if @request.choose_one_project?
        project_type_id = Type.project.id
        conditions << "&!"
        conditions << "source_type_id == #{project_type_id}"
      end
      unless @request.tags.blank?
        tag_ids = @request.tags.collect do |tag_id|
          Integer(tag_id, 10)
        end
        if Target.highlight_keyword_extraction_is_broken?
          conditions << "&&"
          conditions << "query('tag_ids', '#{tag_ids.join(' ')}')"
        else
          tag_ids.each do |tag_id|
            conditions << "&&"
            conditions << "tag_ids @ #{tag_id}"
          end
        end
      end

      if @request.open_issues?
        closed_status_ids = IssueStatus.where(is_closed: true).pluck(:id)
        closed_status_ids.each do |closed_status_id|
          tag_id = Tag.issue_status(closed_status_id).id
          conditions << "&!"
          if Target.highlight_keyword_extraction_is_broken?
            conditions << "query('tag_ids', '#{tag_id}')"
          else
            conditions << "tag_ids @ #{tag_id}"
          end
        end
      end

      conditions << "&!"
      bypass_conditions = [
        private_issue_bypass_condition,
        private_note_bypass_condition,
      ].compact
      if bypass_conditions.blank?
        conditions << "is_private == true"
      else
        conditions << "(is_private == true && " +
                      "!(#{bypass_conditions.join(' || ')}))"
      end

      conditions << "&!"
      bypass_condition = private_container_bypass_condition
      if bypass_condition
        conditions << "(is_container_private == true && !(#{bypass_condition}))"
      else
        conditions << "is_container_private == true"
      end

      unless @request.attachments?
        conditions << "&!"
        conditions << "source_type_id == #{Type.attachment.id}"
      end

      search_types = @request.target_search_types + @request.not_search_types
      search_types.each do |search_type|
        invisible_project_ids =
          project_ids - @request.viewable_project_ids(search_type)
        next unless invisible_project_ids.present?

        source_type_id = Type[search_type].id
        sub_conditions = []
        sub_conditions << "("
        sub_conditions <<
          "in_values(project_id, #{invisible_project_ids.join(', ')})"
        sub_conditions << "&&"
        sub_conditions << "("
        sub_conditions << "source_type_id == #{source_type_id}"
        sub_conditions << "||"
        sub_conditions << "container_type_id == #{source_type_id}"
        sub_conditions << ")"
        sub_conditions << ")"
        conditions << "&!"
        conditions << sub_conditions.join(" ")
      end

      invisible_conditions = [
        invisible_custom_field_condition,
        invisible_issue_condition,
        invisible_tracker_condition(false),
        invisible_tracker_condition(true),
      ].compact
      invisible_conditions.each do |condition|
        conditions << "&!"
        conditions << condition
      end

      # Attachments of projects and versions require the `view_files` permission.
      invisible_files_project_ids =
        project_ids - @request.viewable_project_ids("files")
      if invisible_files_project_ids.present?
        conditions << "&!"
        conditions <<
          "(in_values(project_id, " +
          "#{invisible_files_project_ids.join(', ')}) && " +
          "#{files_condition})"
      end

      conditions.join(" ")
    end

    def collect_not_search_type_conditions
      conditions = []
      @request.not_search_types.each do |not_search_type|
        case not_search_type
        when "files"
          conditions << files_condition
        when "projects"
          conditions << projects_condition
        else
          not_search_type_id = Type[not_search_type].id
          conditions << "source_type_id == #{not_search_type_id}"
          conditions << "container_type_id == #{not_search_type_id}"
        end
      end
      conditions
    end

    def output_columns
      [
        "_score",
        "content_snippets",
        "id",
        "last_modified_at",
        "registered_at",
        "project_id",
        "source_id",
        "source_type_id",
        "title",
        "highlighted_title",
        "tag_ids",
      ]
    end

    def sort_keys
      if @request.order_type == "desc"
        direction = "-"
      else
        direction = ""
      end
      case @request.order_target
      # 'date' is deprecated but maintained for backward compatibility.
      # Use 'last_modified_time' or 'registered_time' explicitly.
      when "date", "last_modified_time"
        [
          "#{direction}last_modified_at",
        ]
      when "registered_time"
        [
          "#{direction}registered_at",
        ]
      else
        # TODO: -_score is useful?
        [
          "#{direction}_score",
          "-last_modified_at",
        ]
      end
    end

    def add_dynamic_column(arguments, prefix, label, options)
      options.each do |name, value|
        arguments["#{prefix}columns[#{label}].#{name}"] = value
      end
    end

    def add_drilldown(arguments, prefix, label, options)
      options.each do |name, value|
        arguments["#{prefix}drilldowns[#{label}].#{name}"] = value
      end
    end

    def add_slice(arguments, label, options)
      options.each do |name, value|
        arguments["slices[#{label}].#{name}"] = value
      end
    end
  end

  class ResultSet
    include Enumerable

    def initialize(response)
      @response = response
    end

    def n_hits
      if @response.success?
        target.n_hits
      else
        0
      end
    end

    def total_n_hits
      if @response.success?
        @response.n_hits
      else
        0
      end
    end

    def elapsed_time
      @response.elapsed_time
    end

    # @return Array<FullTextSearch::Target>
    def records
      return [] unless @response.success?
      @records ||= raw_records.map do |record|
        # Rails.logger.debug(title: record["title_digest"],
        #                    description: record["description_digest"])
        record["last_modified_at"] += Target.time_offset
        record["registered_at"] += Target.time_offset
        record["highlighted_title"] = record["highlighted_title"].html_safe
        record["content_snippets"] = record["content_snippets"].collect do |snippet|
          snippet.html_safe
        end
        Target.new(record)
      end
    end

    def raw_records
      target.records
    end

    def each
      records.each do |record|
        yield record
      end
    end

    def source_drilldown(name)
      # If there is a slice for counting, we use it.
      slice = @response.slices[name]
      return slice.n_hits if slice

      target_id  = Type[name].id
      count = 0
      @response.drilldowns["source_type"].records.each do |record|
        count += record["_nsubrecs"] if record["_key"] == target_id
      end
      @response.drilldowns["container_type"].records.each do |record|
        count += record["_nsubrecs"] if record["_key"] == target_id
      end
      count
    end

    def tag_drilldown
      drilldown = []
      target.drilldowns["tag"].records.each do |record|
        tag_id = record["_key"]
        n_records = record["_nsubrecs"]
        begin
          tag = Tag.find(tag_id)
        rescue ActiveRecord::RecordNotFound => error
          related_targets = records.find_all do |target|
            target.tag_ids.include?(tag_id)
          end
          related_target_ids = related_targets.collect(&:id)
          message = "[full-text-search][searcher][drilldown][tag] "
          message << "unknown tag ID exists: #{tag_id}(#{n_records}) "
          message << "related target IDs: #{related_target_ids.inspect}"
          Rails.logger.warn(message)
          next
        end
        begin
          tag.value
        rescue ActiveRecord::RecordNotFound => error
          message = +"[full-text-search][searcher][drilldown][tag] "
          message << "orphan tag exists: #{tag_id}(#{n_records}): "
          message << "<#{tag.name}>/<#{tag.type.name}>"
          Rails.logger.warn(message)
          next
        end
        drilldown << {
          tag: tag,
          n_records: n_records,
        }
      end
      drilldown
    end

    def tag_drilldowns
      grouped_tag_drilldown = tag_drilldown.group_by do |drilldown|
        drilldown[:tag].type_id
      end
      grouped_tag_drilldown.collect do |type_id, drilldown|
        [TagType.find(type_id), drilldown]
      end
    end

    private
    def target
      @response.slices["type_filtered"] || @response
    end
  end
end
