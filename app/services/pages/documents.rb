# frozen_string_literal: true

module Pages
  # The deliverables a page version holds (docs/design/interactive-pages.md §6.14): the
  # files under documents/ that Flow's document viewer shows on the canvas origin, so a
  # reviewer reads and comments on the file its readers get. The kinds match the viewer's
  # (pages/internal/assets/assets.go viewerKinds).
  module Documents
    FOLDER = "documents/"
    KINDS = {
      ".docx" => "docx", ".pdf" => "pdf", ".xlsx" => "sheet", ".xls" => "sheet", ".csv" => "sheet",
      ".png" => "image", ".jpg" => "image", ".jpeg" => "image", ".gif" => "image", ".webp" => "image", ".avif" => "image"
    }.freeze
    LIMIT = 20

    module_function

    def kind(path)
      KINDS[File.extname(path.to_s).downcase]
    end

    def paths(version)
      return [] unless version

      Array(version.manifest).filter_map { |entry| entry["path"].to_s }
                             .select { |path| path.start_with?(FOLDER) && kind(path) }
                             .sort.first(LIMIT)
    end

    # What Flow's screens show: each document with its viewer's signed address.
    def props(page, version)
      paths(version).map do |path|
        { path: path, name: path.delete_prefix(FOLDER), kind: kind(path),
          url: "#{Pages::Urls.canvas_url(page, version.number, path: escape(path))}?view=document" }
      end
    end

    def escape(path)
      path.split("/").map { |segment| ERB::Util.url_encode(segment) }.join("/")
    end
  end
end
