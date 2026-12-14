# frozen_string_literal: true

require "test_helper"

module Pages
  class BundleTest < ActiveSupport::TestCase
    LIMIT = "The folder is larger than #{PageVersion::MAX_BYTES / 1.megabyte} MiB".freeze

    setup do
      company = create(:company)
      owner = create(:user, company: company)
      project = create(:project, company: company, owner: owner, interactive_pages_enabled: true)
      @page = create(:page, project: project, owner: owner)
    end

    def ingest!(tarball) = Bundle.ingest!(page: @page, tarball: tarball, source: "manual")

    # A gzipped tar of one entry that declares `size` bytes and carries that many
    # zeros: tens of megabytes unpacked, a few kilobytes packed.
    def padded_archive(name:, size:, typeflag: "0", extra: {}, body: true)
      io = StringIO.new("".b)
      Zlib::GzipWriter.wrap(io) do |gz|
        gz.write(Gem::Package::TarHeader.new(name: name, size: size, typeflag: typeflag, mode: 0o644, prefix: "").to_s)
        next unless body

        zeros = "\0".b * 1.megabyte
        (size / 1.megabyte).times { gz.write(zeros) }
        gz.write("\0".b * (size % 1.megabyte))
        gz.write("\0".b * ((512 - (size % 512)) % 512))
        Gem::Package::TarWriter.new(gz) do |tar|
          extra.each { |path, content| tar.add_file_simple(path, 0o644, content.bytesize) { |f| f.write(content) } }
        end
      end
      io.string
    end

    test "a folder becomes the page's next version" do
      version = ingest!(Bundle.from_files("index.html" => "<h1>hi</h1>", "app.js" => "1"))

      assert_equal [ 1, 2, 12 ], [ version.number, version.file_count, version.byte_size ]
      assert_equal 1, @page.reload.latest_version
    end

    test "the same files make no new version" do
      first = ingest!(Bundle.from_files("index.html" => "<h1>hi</h1>"))

      assert_equal first, ingest!(Bundle.from_files("index.html" => "<h1>hi</h1>"))
    end

    # The archive itself is far under the limit, so only what it unpacks to can
    # refuse it.
    test "a small archive that unpacks past the limit is refused" do
      bomb = padded_archive(name: "index.html", size: PageVersion::MAX_BYTES + 1)
      assert_operator bomb.bytesize, :<, 1.megabyte

      error = assert_raises(Bundle::Invalid) { ingest!(bomb) }

      assert_equal LIMIT, error.message
      assert_equal 0, @page.reload.latest_version
    end

    # Refused on the size the header declares, not on what was read: reading
    # first would hold the whole file in memory before the limit is looked at.
    # With nothing behind the header, a read would find no bytes to count.
    test "a file is refused on its declared size, before it is read" do
      header_only = padded_archive(name: "index.html", size: PageVersion::MAX_BYTES + 1, body: false)

      error = assert_raises(Bundle::Invalid) { ingest!(header_only) }

      assert_equal LIMIT, error.message
    end

    # A directory entry is skipped, not read, so its declared size passes the
    # per-file check; the bound on the unpacked stream is what stops it.
    test "an archive that hides its bulk in an entry that is skipped is refused" do
      bomb = padded_archive(name: "assets", typeflag: "5", size: Bundle::MAX_UNPACKED_BYTES + 1.megabyte,
                            extra: { "index.html" => "<h1>hi</h1>" })
      assert_operator bomb.bytesize, :<, 1.megabyte

      error = assert_raises(Bundle::Invalid) { ingest!(bomb) }

      assert_equal LIMIT, error.message
      assert_equal 0, @page.reload.latest_version
    end
  end
end
