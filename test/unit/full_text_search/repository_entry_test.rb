require File.expand_path("../../../test_helper", __FILE__)

module FullTextSearch
  class RepositoryEntryTest < ActiveSupport::TestCase
    StubScmEntry = Struct.new(:path, :kind) do
      def is_file?
        kind == :file
      end

      def is_dir?
        kind == :dir
      end
    end

    class StubScm
      attr_reader :entries_calls

      def initialize(&entries_block)
        @entries_block = entries_block
        @entries_calls = 0
      end

      def sub_path
        ""
      end

      def entries(path, identifier)
        @entries_calls += 1
        @entries_block.call(path, identifier)
      end
    end

    class StubRepository
      attr_reader :id, :scm

      def initialize(id, scm)
        @id = id
        @scm = scm
      end

      def relative_path(path)
        path.delete_prefix("/")
      end
    end

    def test_cached_directory_lookup
      scm = StubScm.new do |path, identifier|
        assert_equal(["trunk/src", "42"], [path, identifier])
        [
          StubScmEntry.new("trunk/src/main.c", :file),
          StubScmEntry.new("trunk/src/a%20b.txt", :file),
          StubScmEntry.new("trunk/src/include", :dir),
        ]
      end
      repository = StubRepository.new(-9001, scm)

      file_entry = RepositoryEntry.new(repository, "/trunk/src/main.c", "42")
      percent_entry = RepositoryEntry.new(repository, "/trunk/src/a%20b.txt", "42")
      dir_entry = RepositoryEntry.new(repository, "/trunk/src/include", "42")
      missing_entry = RepositoryEntry.new(repository, "/trunk/src/missing.c", "42")

      assert_equal([
                     [true, true, false],
                     [true, true, false],
                     [true, false, true],
                     [false, nil, nil],
                     1,
                   ],
                   [
                     [file_entry.exist?, file_entry.file?, file_entry.directory?],
                     [percent_entry.exist?, percent_entry.file?, percent_entry.directory?],
                     [dir_entry.exist?, dir_entry.file?, dir_entry.directory?],
                     [missing_entry.exist?, missing_entry.file?, missing_entry.directory?],
                     scm.entries_calls,
                   ])
    end

    def test_nil_entries_not_cached
      responses = [nil, [StubScmEntry.new("trunk/readme.md", :file)]]
      scm = StubScm.new { |_path, _identifier| responses.shift }
      repository = StubRepository.new(-9002, scm)

      first = RepositoryEntry.new(repository, "/trunk/readme.md", "10")
      second = RepositoryEntry.new(repository, "/trunk/readme.md", "10")

      assert_equal([false, true, 2],
                   [first.exist?, second.file?, scm.entries_calls])
    end
  end
end
