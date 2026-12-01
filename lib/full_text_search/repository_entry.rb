require "uri"

module FullTextSearch
  class RepositoryEntry
    class << self
      def subpath_prefix(repository)
        return nil unless defined?(Repository::Subversion) && repository.is_a?(Repository::Subversion)
        parser = URI::RFC2396_PARSER
        unenc_url = parser.unescape(repository.url.to_s).sub(%r{/+\z}, "")
        unenc_root = parser.unescape(repository.root_url.to_s).sub(%r{/+\z}, "")
        return nil if unenc_root.empty? || unenc_url.length <= unenc_root.length
        return nil unless unenc_url.downcase.start_with?("#{unenc_root.downcase}/")
        unenc_url[unenc_root.length..]
      end

      def in_repo_relative_path(repository, path)
        sub_prefix = subpath_prefix(repository)
        if sub_prefix && path.to_s.start_with?("/")
          norm = path.to_s.sub(%r{/+\z}, "")
          return nil unless norm == sub_prefix || norm.start_with?("#{sub_prefix}/")
          return norm == sub_prefix ? "" : norm[(sub_prefix.length + 1)..]
        end
        repository.relative_path(path)
      end
    end

    attr_reader :path
    def initialize(repository, path, identifier)
      @repository = repository
      @path = path
      @identifier = identifier
      @entry = fetch_entry
    end

    def exist?
      not @entry.nil?
    end

    def file?
      @entry and @entry.is_file?
    end

    def directory?
      @entry and @entry.is_dir?
    end

    def cat(&block)
      trace("Fetched content") do
        @repository.scm.cat_io(@path, @identifier, &block)
      end
    end

    private
    def fetch_entry
      trace("Fetched an entry") do
        relative_path = self.class.in_repo_relative_path(@repository, @path)
        return nil if relative_path.nil?
        parts = relative_path.to_s.split(%r{[\/\\]}).select {|n| !n.blank?}
        search_path = parts[0..-2].join('/')
        search_name = parts[-1]
        if search_path.blank? and search_name.blank?
          @repository.entry(relative_path, @identifier)
        else
          entries = fetch_entries(search_path)
          entries&.detect {|entry| entry.name == search_name}
        end
      end
    end

    @@cache_mutex = Mutex.new
    @@cached_entries = {}
    def fetch_entries(path)
      trace("Fetched entries") do
        cache_key = [@repository.id, path, @identifier]
        @@cache_mutex.synchronize do
          @@cached_entries[cache_key] ||=
            @repository.scm.entries(path, @identifier)
        end
      end
    end

    def trace(label)
      tracer = Tracer.new("[repository-entry]")
      tracer_data = [
        ["Repository", @repository.id],
        ["path", @path],
        ["identifier", @identifier],
      ]
      begin
        yield
      ensure
        tracer.trace(:info, label, tracer_data)
      end
    end
  end
end
