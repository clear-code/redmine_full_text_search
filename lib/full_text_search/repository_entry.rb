module FullTextSearch
  class RepositoryEntry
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
        return nil if out_of_sub_path?
        relative_path = @repository.relative_path(@path)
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

    def out_of_sub_path?
      return false unless @repository.is_a?(Repository::Subversion)
      # Subversion can register a repository with a sub path such as
      # `file:///repository/dir`. Redmine creates `Change` for all
      # changed paths from the repository root, but only files under
      # the registered path (`/dir`) are search targets in that case.
      sub_path = @repository.scm.sub_path
      return false if sub_path.empty?
      not (@path == sub_path or @path.start_with?("#{sub_path}/"))
    end

    @@cache_mutex = Mutex.new
    @@cached_entries = {}
    MAX_CACHED_ENTRIES = 20_000
    def fetch_entries(path)
      trace("Fetched entries") do
        cache_key = [@repository.id, path, @identifier]
        @@cache_mutex.synchronize do
          return @@cached_entries[cache_key] if @@cached_entries.key?(cache_key)
        end
        entries = @repository.scm.entries(path, @identifier)
        @@cache_mutex.synchronize do
          @@cached_entries.clear if @@cached_entries.size >= MAX_CACHED_ENTRIES
          @@cached_entries[cache_key] = entries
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
