# frozen_string_literal: true

require "rubygems/package"
require "zlib"

module Pages
  # Turns a gzipped tar of a folder into the page's next version: every file under
  # the version's prefix, where `pages` serves it, and the bundle itself, which a
  # session's workspace is filled from (docs/design/interactive-pages.md §6.4).
  # The same files as the latest version make no new one: that version is returned.
  class Bundle
    class Invalid < StandardError; end

    Entry = Data.define(:path, :content)

    # What the archive may unpack to in all: the files, plus the headers and
    # padding tar puts around each, plus room for directory entries. Files are
    # bounded one by one as they are read; this bounds what is skipped unread
    # (a directory entry that declares a size, trailing data).
    MAX_UNPACKED_BYTES = (2 * PageVersion::MAX_BYTES) + 16.megabytes

    # Stops the tar reader once it has pulled the limit out of the gzip stream.
    # No single read is allowed past it either, so a declared size cannot make
    # one allocate more. It has no `seek`, so the tar reader only reads forward.
    class BoundedReader
      def initialize(io, limit)
        @io = io
        @limit = limit
      end

      def read(length = nil, *)
        room = @limit - @io.pos + 1
        chunk = @io.read(length ? [ length, room ].min : room)
        raise Invalid, "The folder is larger than #{PageVersion::MAX_BYTES / 1.megabyte} MiB" if @io.pos > @limit

        chunk
      end

      def pos = @io.pos
      def eof? = @io.eof?
      def getc = @io.getc
    end

    def self.ingest!(page:, tarball:, source:, session: nil)
      new(page, tarball).ingest!(source: source, session: session)
    end

    # A one-file bundle, for a page created from HTML rather than a folder.
    def self.from_files(files)
      io = StringIO.new("".b)
      Zlib::GzipWriter.wrap(io) do |gz|
        Gem::Package::TarWriter.new(gz) do |tar|
          files.each { |path, content| tar.add_file_simple(path, 0o644, content.bytesize) { |f| f.write(content) } }
        end
      end
      io.string
    end

    def initialize(page, tarball)
      @page = page
      @tarball = tarball.to_s.b
    end

    def ingest!(source:, session: nil)
      raise Invalid, "The folder is larger than #{PageVersion::MAX_BYTES / 1.megabyte} MiB" if @tarball.bytesize > PageVersion::MAX_BYTES

      entries = read_entries
      validate!(entries)
      latest = @page.reload.latest
      return latest if latest && same_files?(latest, entries)

      attempts = 0
      begin
        attempts += 1
        version = store_version(entries, source: source, session: session)
      rescue ActiveRecord::RecordNotUnique
        retry if attempts < 3
        raise
      end
      Events.version(@page, version)
      version
    end

    private

    def store = ::Shrine.storages[:store]

    # The files go up before the row is written, outside any transaction; a number
    # another publish took first fails the unique index and is tried again.
    def store_version(entries, source:, session:)
      number = @page.reload.latest_version + 1
      version = @page.versions.build(number: number, source: source, created_by_session: session,
                                     manifest: manifest(entries), byte_size: entries.sum { |e| e.content.bytesize },
                                     file_count: entries.size)
      entries.each do |entry|
        store.upload(StringIO.new(entry.content), version.file_key(entry.path),
                     shrine_metadata: { "mime_type" => content_type(entry.path) })
      end
      store.upload(StringIO.new(@tarball), version.bundle_key)
      Page.transaction do
        version.save!
        Page.where(id: @page.id).where("latest_version < ?", number).update_all(latest_version: number, updated_at: Time.current)
      end
      @page.reload
      version
    end

    def read_entries
      entries = []
      total = 0
      Zlib::GzipReader.wrap(StringIO.new(@tarball)) do |gz|
        Gem::Package::TarReader.new(BoundedReader.new(gz, MAX_UNPACKED_BYTES)) do |tar|
          tar.each do |entry|
            next if entry.directory?
            raise Invalid, "Only regular files can be published (#{entry.full_name})" unless entry.file?

            path = normalize(entry.full_name)
            # The size the header declares, before a byte of the file is read: a
            # small archive can unpack to gigabytes, and `read` takes it whole.
            total += entry.header.size
            raise Invalid, "The folder is larger than #{PageVersion::MAX_BYTES / 1.megabyte} MiB" if total > PageVersion::MAX_BYTES

            content = entry.read.to_s.b

            entries << Entry.new(path: path, content: content)
            raise Invalid, "The folder has more than #{PageVersion::MAX_FILES} files" if entries.size > PageVersion::MAX_FILES
          end
        end
      end
      entries
    rescue Zlib::Error, Gem::Package::TarInvalidError => e
      raise Invalid, "The folder could not be read: #{e.message}"
    end

    def normalize(name)
      path = name.to_s.sub(%r{\A\./}, "")
      raise Invalid, "Unsafe path #{name.inspect}" unless SafeRelativePath.valid?(path)

      path
    end

    def validate!(entries)
      raise Invalid, "The folder is empty" if entries.empty?
      raise Invalid, "The folder needs an index.html at its top" unless entries.any? { |e| e.path == "index.html" }
    end

    def manifest(entries)
      entries.map do |e|
        { "path" => e.path, "size" => e.content.bytesize, "content_type" => content_type(e.path),
          "sha256" => Digest::SHA256.hexdigest(e.content) }
      end
    end

    def same_files?(version, entries)
      digests = ->(list) { list.to_h { |file| [ file["path"], file["sha256"] ] } }
      digests.call(Array(version.manifest)) == digests.call(manifest(entries))
    end

    def content_type(path)
      Marcel::MimeType.for(name: path) || "application/octet-stream"
    end
  end
end
