module FullTextSearch
  class RepositoryEntry
    class << self
      def out_of_sub_path?(repository, path)
        return false unless repository.is_a?(Repository::Subversion)
        # Subversion can register a repository with a sub path such as
        # `file:///repository/dir`. Redmine creates `Change` for all
        # changed paths from the repository root, but only files under
        # the registered path (`/dir`) are search targets in that case.
        sub_path = repository.scm.sub_path
        return false if sub_path.empty?
        not (path == sub_path or path.start_with?("#{sub_path}/"))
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
        path = @path
        if subversion?
          # We remove the leading `/` to avoid a Redmine bug. Redmine
          # encodes `root_url` twice for a path that starts with `/`.
          # See also: https://www.redmine.org/issues/7505#note-6
          path = @repository.relative_path(@path).delete_prefix("/")
        end
        begin
          @repository.scm.cat_io(path, @identifier, &block)
        rescue Redmine::Scm::Adapters::CommandFailed => error
          # SCM adapters in Redmine wrap errors raised in the block
          # (e.g. `ChupaText::HTTPServerNetworkError`) by `CommandFailed`.
          # If the wrapped error is retryable, we re-raise it.
          if TextExtractor.retryable_error?(error.cause)
            raise error.cause
          else
            raise
          end
        end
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
          entries&.[](search_name)
        end
      end
    end

    def subversion?
      @repository.is_a?(Repository::Subversion)
    end

    def out_of_sub_path?
      self.class.out_of_sub_path?(@repository, @path)
    end

    CachedEntry = Data.define(:file, :directory) do
      def is_file?
        file
      end

      def is_dir?
        directory
      end
    end
    FILE_ENTRY = CachedEntry.new(true, false).freeze
    DIRECTORY_ENTRY = CachedEntry.new(false, true).freeze
    OTHER_ENTRY = CachedEntry.new(false, false).freeze
    private_constant :CachedEntry, :FILE_ENTRY, :DIRECTORY_ENTRY, :OTHER_ENTRY

    @@cache_mutex = Mutex.new
    @@cached_entries = {}
    MAX_CACHED_ENTRIES = 1_000
    def fetch_entries(path)
      trace("Fetched entries") do
        cache_key = [@repository.id, path, @identifier]
        cached_entries = @@cache_mutex.synchronize do
          @@cached_entries[cache_key]
        end
        next cached_entries if cached_entries

        entries = @repository.scm.entries(path, @identifier)
        # We don't cache `nil` because it may be a temporary failure.
        next nil if entries.nil?

        cached_entries = {}
        entries.each do |entry|
          cached_entry =
            if entry.is_file?
              FILE_ENTRY
            elsif entry.is_dir?
              DIRECTORY_ENTRY
            else
              OTHER_ENTRY
            end
          cached_entries[File.basename(entry.path)] = cached_entry
        end
        cached_entries.freeze

        @@cache_mutex.synchronize do
          if @@cached_entries.size >= MAX_CACHED_ENTRIES
            # Remove the oldest one.
            @@cached_entries.shift
          end
          @@cached_entries[cache_key] = cached_entries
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
