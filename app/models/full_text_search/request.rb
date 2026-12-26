module FullTextSearch
  class Request
    include ActiveModel::Model
    extend ActiveModel::Naming

    attr_accessor :search_id

    attr_accessor :user
    attr_accessor :project

    attr_writer :q
    attr_accessor :scope
    attr_writer :all_words
    attr_writer :titles_only
    attr_writer :attachments
    attr_writer :open_issues
    attr_accessor :offset
    attr_accessor :limit
    attr_accessor :format
    attr_writer :order_target
    attr_writer :order_type
    attr_writer :options
    attr_accessor :tags
    attr_writer :semantic
    attr_writer :fuzzy

    Redmine::Search.available_search_types.each do |type|
      attr_accessor type
    end

    def initialize(*args, &block)
      Redmine::Search.available_search_types.each do |type|
        setter = "#{type}="
        # A plugin can register a search type after this class is loaded
        # (e.g. redmine_knowledgebase registers "kb_articles" in
        # config.after_initialize), so an accessor may not exist for it.
        next unless respond_to?(setter)
        __send__(setter, 1)
      end
      super
      @search_id ||= Time.zone.now.to_f.to_s
    end

    def to_params(custom_params={})
      params = {
        "search_id" => search_id,
        "q" => q,
        "scope" => scope,
        "all_words" => all_words,
        "titles_only" => titles_only,
        "attachments" => attachments,
        "open_issues" => open_issues,
        "offset" => offset,
        "limit" => limit,
        "order_target" => custom_params[:order_target] || order_target,
        "order_type" => custom_params[:order_type] || order_type,
        "options" => options,
        "semantic" => semantic,
        "fuzzy" => fuzzy,
      }
      to_params_types(params, custom_params)
      to_params_order_type(params, custom_params)
      to_params_tags(params, custom_params)
      params
    end

    def have_condition?
      return true if q.present?
      return true if tags.present?
      return true if open_issues?
      return true if (search_types - target_search_types).present?
      false
    end

    def target_project
      @target_project ||= compute_target_project
    end

    def target_project_ids
      @target_project_ids ||= compute_target_project_ids
    end

    def choose_one_project?
      target_project.present?
    end

    def q
      (@q || "").strip
    end
    alias_method :query, :q

    def all_words
      @all_words.presence || "1"
    end

    def all_words?
      all_words == "1"
    end

    def titles_only
      @titles_only.presence || "0"
    end

    def titles_only?
      titles_only == "1"
    end

    def attachments
      @attachments.presence || "1"
    end

    def attachments?
      case attachments
      when "1", "only"
        true
      else
        false
      end
    end

    def attachments_only?
      attachments == "only"
    end

    def open_issues
      @open_issues.presence || "0"
    end

    def open_issues?
      open_issues == "1"
    end

    def order_target
      @order_target.presence || "score"
    end

    def order_type
      @order_type.presence || "desc"
    end

    def options
      @options.presence || "0"
    end

    def fuzzy
      @fuzzy.presence || "0"
    end

    def fuzzy?
      fuzzy == "1"
    end

    def semantic
      @semantic.presence || "0"
    end

    def semantic?
      semantic == "1"
    end

    def search_types
      @search_types ||= compute_search_types
    end

    def not_search_types
      @not_search_types ||= compute_not_search_types
    end

    def target_search_types
      @target_search_types ||= compute_target_search_types
    end

    def target?(type)
      case type
      when :all
        search_types == target_search_types
      else
        target_search_types.include?(type) and
          (not target?(:all))
      end
    end

    def viewable_project_ids(type)
      viewable_projects = Project.allowed_to(user, resolve_permission(type))
      viewable_projects.pluck(:id)
    end

    def all_private_issues_visible_project_ids
      return [] unless user.logged?
      # For administrators, all projects are targeted.
      condition = Project.allowed_to_condition(user, :view_issues) do |role|
        if role.issues_visibility == "all"
          "1=1"
        else
          "1=0"
        end
      end
      Project.where(condition).pluck(:id)
    end

    def only_own_issues_visible_project_ids
      return [] unless user.logged?
      not_own_condition = Project.allowed_to_condition(user, :view_issues) do |role|
        if role.issues_visibility == "own"
          "1=0"
        else
          "1=1"
        end
      end
      # Exclude projects where the user has a role other than "own".
      # So only projects where the user has only "own" roles remain.
      viewable_project_ids("issues") - Project.where(not_own_condition).pluck(:id)
    end

    def tracker_visible_project_ids(tracker, is_private)
      condition = Project.allowed_to_condition(user, :view_issues) do |role|
        # If others' issues aren't visible, `only_own_issues_visible_project_ids`
        # is enough.
        # So check whether others' issues are also visible.
        if others_issues_visible?(role, is_private) and
           role.permissions_tracker?(:view_issues, tracker)
          "1=1"
        else
          "1=0"
        end
      end
      Project.where(condition).pluck(:id)
    end

    def invisible_tracker_project_ids(is_private)
      if is_private
        # If private issues are visible, own issues are also visible.
        # So don't exclude own issues.
        project_ids = all_private_issues_visible_project_ids
      else
        # Projects where issues other than own issues are also visible.
        project_ids =
          viewable_project_ids("issues") - only_own_issues_visible_project_ids
      end
      # Remove projects where all trackers are visible.
      # The rest have invisible trackers.
      project_ids - tracker_visible_project_ids(nil, is_private)
    end

    def own_issue_ids(project_ids)
      Issue
        .visible(user)
        .where(project_id: project_ids)
        .where("author_id = ? OR assigned_to_id IN (?)",
               user.id,
               [user.id] + user.groups.pluck(:id))
        .pluck(:id)
    end

    def private_notes_visible_project_ids
      Project.allowed_to(user, :view_private_notes).pluck(:id)
    end

    def tag_drilldown?(tag_type_id)
      each_tag.any? do |tag|
        tag.type_id == tag_type_id
      end
    end

    private
    def compute_target_project
      case scope
      when "all", "bookmarks", "my_projects", "subprojects"
        nil
      else
        @project
      end
    end

    def compute_target_project_ids
      case scope
      when "all"
        user.visible_project_ids
      when "bookmarks"
        user.bookmarked_project_ids & user.visible_project_ids
      when "my_projects"
        user.projects.ids & user.visible_project_ids
      when "subprojects"
        return user.visible_project_ids unless @project
        @project.self_and_descendants.active.ids & user.visible_project_ids
      else
        return user.visible_project_ids unless @project
        [@project.id] & user.visible_project_ids
      end
    end

    def resolve_permission(type)
      # See also the definitions of the permissions in Redmine:
      # https://github.com/redmine/redmine/blob/7.0.4/lib/redmine/preparation.rb#L35-L167
      case type
      when "changes"
        :browse_repository
      when "journals"
        :view_issues
      when "projects"
        :view_project
      else
        :"view_#{type}"
      end
    end

    def compute_available_search_types
      Redmine::Search.available_search_types.select do |type|
        Type.available?(type)
      end
    end

    def compute_search_types
      types = compute_available_search_types
      return types unless choose_one_project?

      types.delete("projects")
      types.select do |type|
        user.allowed_to?(resolve_permission(type), target_project)
      end
    end

    def compute_not_search_types
      compute_available_search_types - target_search_types
    end

    def compute_target_search_types
      target_types = search_types.select do |type|
        __send__(type) == "1"
      end
      if target_types.empty?
        search_types
      else
        target_types
      end
    end

    def to_params_types(params, custom_params)
      types = custom_params[:types]
      case types
      when :all
        search_types.each do |type|
          params[type] = "1"
        end
      when nil
        target_search_types.each do |type|
          params[type] = "1"
        end
      else
        types.each do |type|
          params[type] = "1"
        end
      end
    end

    def to_params_order_type(params, custom_params)
      if custom_params[:invert_order_type]
        params["order_type"] =
          (params["order_type"] == "desc" ? "asc" : "desc")
      end
    end

    def to_params_tags(params, custom_params)
      custom_tags = custom_params[:tags] || []
      deselect_tag_type = custom_params[:deselect_tag_type]
      tags = []
      each_tag do |tag|
        tag_type_id = tag.type_id
        next if tag_type_id == deselect_tag_type
        next if custom_tags.any? {|custom_tag| custom_tag.type_id == tag_type_id}
        tags << tag
      end
      params["tags"] = (tags + custom_tags).collect(&:id)
    end

    def each_tag
      return to_enum(__method__) unless block_given?
      (tags || []).each do |tag_id|
        yield(Tag.find(Integer(tag_id, 10)))
      end
    end

    # This follows `Issue#visible?` in Redmine.
    # https://github.com/redmine/redmine/blob/7.0.4/app/models/issue.rb#L180-L203
    def others_issues_visible?(role, is_private)
      return !is_private unless user.logged?

      case role.issues_visibility
      when "all"
        true
      when "default"
        !is_private
      else
        false
      end
    end
  end
end
