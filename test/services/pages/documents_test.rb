# frozen_string_literal: true

require "test_helper"

module Pages
  class DocumentsTest < ActiveSupport::TestCase
    setup do
      @page = create(:page, :published)
      @version = @page.latest
    end

    def files(*paths)
      @version.update!(manifest: paths.map { |path| { "path" => path, "size" => 1 } })
    end

    test "a version's documents are its viewable files under documents/, in order" do
      files("index.html", "documents/b.pdf", "documents/notes.txt", "report.docx", "documents/sub/A.DOCX",
            "documents/a.xlsx", "documents/chart.png")

      assert_equal [ "documents/a.xlsx", "documents/b.pdf", "documents/chart.png", "documents/sub/A.DOCX" ],
                   Documents.paths(@version)
      assert_equal [], Documents.paths(nil)
    end

    test "every document of a version is listed, however many there are" do
      documents = Array.new(25) { |i| format("documents/%02d.pdf", i) }
      files(*documents)

      assert_equal documents, Documents.paths(@version)
      assert_equal documents, Documents.props(@page, @version).pluck(:path)
    end

    test "each document's props carry its kind and the viewer's signed address, escaped" do
      files("documents/Q4 plan.docx", "documents/data.csv")

      docx, csv = Documents.props(@page, @version)

      assert_equal [ "documents/data.csv", "data.csv", "sheet" ], csv.values_at(:path, :name, :kind)
      assert_equal [ "documents/Q4 plan.docx", "Q4 plan.docx", "docx" ], docx.values_at(:path, :name, :kind)
      assert docx[:url].start_with?("#{Urls.canvas_origin(@page)}/v/#{@version.number}/")
      assert docx[:url].end_with?("/documents/Q4%20plan.docx?view=document"), docx[:url]
    end
  end
end
