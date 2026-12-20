module FullTextSearch
  class MarkupParser
    include ERB::Util
    include ActionView::Helpers
    include Rails.application.routes.url_helpers
    include ApplicationHelper

    class << self
      def cached_admin_user
        return User.admin.first if defined?(Rails) && Rails.env.test?

        conn = User.connection
        schema = conn.respond_to?(:current_schema) ? conn.current_schema : nil
        key = [conn.current_database, schema]
        @admin_cache_mutex ||= Mutex.new
        @admin_cache ||= {}
        @admin_cache_mutex.synchronize do
          return @admin_cache[key] if @admin_cache.key?(key)
        end
        admin = User.admin.first
        return nil unless admin

        @admin_cache_mutex.synchronize do
          @admin_cache[key] = admin
        end
      end

      def reset_cache!
        @admin_cache_mutex ||= Mutex.new
        @admin_cache_mutex.synchronize do
          @admin_cache = {}
        end
        Thread.current[:full_text_search_markup_welcome_controller] = nil
      end
    end

    def initialize(project)
      @project = project
      @controller_initialized = false
    end

    def parse(object, attribute, options={})
      if object.respond_to?(attribute) && object.public_send(attribute).blank?
        return ["", []]
      end

      unless @controller_initialized
        ctrl = (Thread.current[:full_text_search_markup_welcome_controller] ||= begin
          c = WelcomeController.new
          c.request = ActionDispatch::Request.new({})
          c
        end)
        assign_controller(ctrl)
        @controller_initialized = true
      end

      html = with_user(self.class.cached_admin_user) do
        textilizable(object, attribute, options)
      end
      return ["", []] unless html.present?

      document = Document.new
      parser = Nokogiri::HTML::SAX::Parser.new(document, html.encoding)
      parser.parse(html)
      [document.text.strip, document.tag_ids]
    end

    private
    def with_user(user)
      current_user = User.current
      begin
        User.current = user
        yield
      ensure
        User.current = current_user
      end
    end

    class Document < Nokogiri::XML::SAX::Document
      attr_reader :text
      attr_reader :tag_ids
      def initialize
        @text = +""
        @tag_ids = []

        @tag_stack = []
        @attributes_stack =[]
        @in_body = false
      end

      def start_element(name, attributes=[])
        @tag_stack.push(name)
        @attributes_stack.push(attributes)
        unless @in_body
          @in_body = (@tag_stack == ["html", "body"])
          return
        end
      end

      def end_element(name)
        @attributes_stack.pop
        @tag_stack.pop
        return unless @in_body

        if name == "body" and @tag_stack == ["html"]
          @in_body = false
          return
        end
      end

      def characters(text)
        @text << text if in_target_text?
      end

      private
      def in_target_text?
        return false unless @in_body

        @attributes_stack.last.each do |name, value|
          case name
          when "class"
            return false if value.split(/\s+/).include?("wiki-anchor")
          end
        end
        true
      end
    end
  end
end
