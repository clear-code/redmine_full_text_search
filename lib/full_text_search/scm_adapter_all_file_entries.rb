require "chupa-text/sax-parser"

# For auto load
Redmine::Scm::Adapters::GitAdapter
Redmine::Scm::Adapters::SubversionAdapter

# TODO: Submit a patch to Redmine

module Redmine
  module Scm
    module Adapters
      class GitAdapter
        def all_file_entries(identifier=nil)
          entries = Entries.new
          identifier ||= "HEAD"
          cmd_args = [
            "ls-tree",
            "-l",
            "-r",
            "--full-tree",
            "#{identifier}:",
          ]
          git_cmd(cmd_args) do |io|
            io.each_line do |line|
              e = line.chomp.to_s
              if e =~ /^\d+\s+(\w+)\s+([0-9a-f]{40})\s+([0-9-]+)\t(.+)$/
                type = $1
                sha  = $2
                size = $3
                full_path = $4.force_encoding(@path_encoding)
                next if type != "blob"
                full_path_utf8 = scm_iconv('UTF-8', @path_encoding, full_path)
                attributes = {
                  :name => full_path_utf8,
                  :path => full_path_utf8,
                  :kind => "file",
                  :size => size.to_i(10),
                  :lastrev => lastrev(full_path, identifier),
                }
                entries << Entry.new(attributes)
              end
            end
          end
          entries.sort_by do |entry|
            entry.path
          end
        rescue ScmCommandAborted
          # `nil` means that we can't get entries.
          # `[]` means that there are no entries.
          nil
        end
      end

      class SubversionAdapter
        class ListListener < ChupaText::SAXListener
          def initialize(path_prefix, entries)
            @path_prefix = path_prefix
            @entries = entries
            @text = +""
            @entry_attributes = nil
            @revision_attributes = nil
          end

          def start_element(uri, local_name, qname, attributes)
            @text = +""
            case local_name
            when "entry"
              @entry_attributes = {
                kind: attributes["kind"],
              }
            when "commit"
              @revision_attributes = {
                identifier: attributes["revision"],
              }
            end
          end

          def end_element(uri, local_name, qname)
            case local_name
            when "name"
              path = "#{@path_prefix}#{@text}"
              @entry_attributes[:name] = CGI.unescape(path)
              @entry_attributes[:path] = path
            when "size"
              @entry_attributes[:size] = Integer(@text, 10)
            when "author"
              @revision_attributes[:author] = @text
            when "date"
              @revision_attributes[:date] = Time.iso8601(@text).localtime
            when "entry"
              if @entry_attributes[:kind] == "file"
                @entries << Entry.new(@entry_attributes)
              end
              @entry_attributes = nil
            when "commit"
              @entry_attributes[:lastrev] = Revision.new(@revision_attributes)
              @revision_attributes = nil
            end
            @text = +""
          end

          def characters(text)
            @text << text
          end
        end

        class FastFileListListener < ChupaText::SAXListener
          def initialize(path_prefix, batch_size, &on_slice)
            @path_prefix = path_prefix
            @batch_size = batch_size
            @on_slice = on_slice
            @batch = []
            @is_file = false
            @cur_path = nil
            @cur_rev = nil
            @text_buffer = nil
          end

          def start_element(_uri, local_name, _qname, attributes)
            case local_name
            when "entry"
              @is_file = (attributes["kind"] == "file")
              @cur_path = nil
              @cur_rev = nil
              @text_buffer = nil
            when "name"
              @text_buffer = +"" if @is_file
            when "commit"
              @cur_rev = attributes["revision"] if @is_file
              @text_buffer = nil
            else
              @text_buffer = nil
            end
          end

          def end_element(_uri, local_name, _qname)
            case local_name
            when "name"
              if @is_file && @text_buffer && !@text_buffer.empty?
                @cur_path = "#{@path_prefix}#{@text_buffer}"
              end
              @text_buffer = nil
            when "entry"
              if @is_file && @cur_path && @cur_rev && !@cur_rev.empty?
                @batch << [@cur_path, @cur_rev]
                if @batch.size >= @batch_size
                  @on_slice.call(@batch)
                  @batch = []
                end
              end
              @is_file = false
              @cur_path = nil
              @cur_rev = nil
            else
              @text_buffer = nil
            end
          end

          def characters(text)
            @text_buffer << text if @text_buffer
          end

          def flush
            if @batch.any?
              @on_slice.call(@batch)
              @batch = []
            end
          end
        end

        class ImmediateListListener < ChupaText::SAXListener
          attr_reader :files, :dirs

          def initialize(path_prefix, rel_prefix)
            @path_prefix = path_prefix
            @rel_prefix = rel_prefix
            @files = []
            @dirs = []
            @kind = nil
            @cur_name = nil
            @cur_rev = nil
            @text_buffer = nil
          end

          def start_element(_uri, local_name, _qname, attributes)
            case local_name
            when "entry"
              @kind = attributes["kind"]
              @cur_name = nil
              @cur_rev = nil
              @text_buffer = nil
            when "name"
              @text_buffer = +"" if @kind
            when "commit"
              @cur_rev = attributes["revision"] if @kind == "file"
              @text_buffer = nil
            else
              @text_buffer = nil
            end
          end

          def end_element(_uri, local_name, _qname)
            case local_name
            when "name"
              if @kind && @text_buffer && !@text_buffer.empty?
                @cur_name = @text_buffer
              end
              @text_buffer = nil
            when "entry"
              if @cur_name
                if @kind == "file" && @cur_rev && !@cur_rev.empty?
                  @files << ["#{@path_prefix}#{@cur_name}", @cur_rev]
                elsif @kind == "dir"
                  @dirs << "#{@rel_prefix}#{@cur_name}"
                end
              end
              @kind = nil
              @cur_name = nil
              @cur_rev = nil
            else
              @text_buffer = nil
            end
          end

          def characters(text)
            @text_buffer << text if @text_buffer
          end
        end

        def sub_path
          return "" if root_url.blank?
          # `root_url` is encoded because it's the result of `svn info`.
          # `url` isn't encoded because it's the user input as is.
          # So we unencode `root_url` to compare them.
          unencoded_root_url = Addressable::URI.unencode(root_url)
          # `svn info` normalizes scheme and host to lower case.
          # So we ignore case to compare them.
          root_url_pattern = /\A#{Regexp.escape(unencoded_root_url)}/i
          return "" unless url.match?(root_url_pattern)
          url.sub(root_url_pattern, "").chomp("/")
        end

        def immediate_entries(sub_dir="", identifier=nil)
          clean_sub = sub_dir.to_s.sub(%r{\A/+}, "").sub(%r{/+\z}, "")
          rel_prefix = clean_sub.empty? ? "" : "#{clean_sub}/"
          path_prefix = "#{sub_path}/#{rel_prefix}"
          rev = (identifier && identifier.to_i > 0) ? identifier.to_i : "HEAD"
          root = target(clean_sub)
          cmd = "#{self.class.sq_bin} list --depth immediates --xml "
          cmd << "--revision #{rev} "
          cmd << root
          cmd << credentials_string
          listener = ImmediateListListener.new(path_prefix, rel_prefix)
          parse_failed = false
          shellout(cmd) do |io|
            begin
              parser = ChupaText::SAXParser.new(io, listener)
              parser.parse
            rescue ChupaText::SAXParser::ParseError => e
              parse_failed = true
              logger.error("Error parsing svn immediate output: #{e.message}") if logger
            end
          end
          return nil if parse_failed || ($? && $?.exitstatus != 0)
          {files: listener.files, dirs: listener.dirs}
        rescue ScmCommandAborted, CommandFailed => e
          logger.error("Error listing svn immediate entries: #{e.message}") if logger
          nil
        end

        def each_file_entry_slice(sub_dir: "", identifier: nil, batch_size: 2000, &block)
          clean_sub = sub_dir.to_s.sub(%r{\A/+}, "").sub(%r{/+\z}, "")
          rel_prefix = clean_sub.empty? ? "" : "#{clean_sub}/"
          path_prefix = "#{sub_path}/#{rel_prefix}"
          rev = (identifier && identifier.to_i > 0) ? identifier.to_i : "HEAD"
          root = target(clean_sub)
          cmd = "#{self.class.sq_bin} list --recursive --xml "
          cmd << "--revision #{rev} "
          cmd << root
          cmd << credentials_string
          listener = FastFileListListener.new(path_prefix, batch_size, &block)
          parse_failed = false
          shellout(cmd) do |io|
            begin
              parser = ChupaText::SAXParser.new(io, listener)
              parser.parse
              listener.flush
            rescue ChupaText::SAXParser::ParseError => e
              parse_failed = true
              logger.error("Error parsing svn output: #{e.message}") if logger
            end
          end
          return false if parse_failed || ($? && $?.exitstatus != 0)
          true
        rescue ScmCommandAborted, CommandFailed => e
          logger.error("Error streaming svn entries: #{e.message}") if logger
          false
        end

        def all_file_entries(identifier=nil)
          prefix = "#{sub_path}/"
          if identifier and identifier.to_i > 0
            identifier = identifier.to_i
          else
            identifier = "HEAD"
          end
          entries = Entries.new
          root = target("")
          cmd = "#{self.class.sq_bin} list --recursive --xml "
          cmd << "--revision #{identifier} "
          cmd << root
          cmd << credentials_string
          shellout(cmd) do |io|
            listener = ListListener.new(prefix, entries)
            begin
              parser = ChupaText::SAXParser.new(io, listener)
              parser.parse
            rescue ChupaText::SAXParser::ParseError => e
              logger.error("Error parsing svn output: #{e.message}")
              logger.error(e.backtrace.join("\n"))
            end
          end
          # `nil` means that we can't get entries.
          # `[]` means that there are no entries.
          return nil if $? && $?.exitstatus != 0

          logger.debug("Found #{entries.size} entries in the repository for #{root}") if logger && logger.debug?
          entries.sort_by do |entry|
            entry.path
          end
        end
      end
    end
  end
end

# For auto load
module FullTextSearch
  module ScmAdapterAllFileEntries
  end
end
