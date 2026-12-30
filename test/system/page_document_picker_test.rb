# frozen_string_literal: true

require "application_system_test_case"

# E2E: finding a document of a page version by name. A click on selected text makes the browser
# itself drop the selection, after the click handlers, so only a real browser shows whether
# typing replaces the shown name or joins it.
class PageDocumentPickerTest < ApplicationSystemTestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, :product_tour_finished, company: @company,
                                                          password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @page = create(:page, project: @project, owner: @user, latest_version: 1)
    create(:page_version, page: @page, number: 1, manifest: [
      { "path" => "index.html" }, { "path" => "documents/report.docx" }, { "path" => "documents/sheet.xlsx" }
    ])
    LoginPage.new.tap(&:load).sign_in(@user.email, AuthHelper::TEST_PASSWORD)
    assert_current_path "/company/#{@company.slug}/projects", wait: 10
  end

  test "typing replaces the shown name after every click, also after Escape and a second click" do
    screen = PageScreenPage.new
    screen.load(company_slug: @company.slug, project_id: @project.id, page_id: @page.id)

    screen.document_picker.click
    assert_selector "[role=option]", text: "report.docx"
    screen.document_picker.send_keys(:escape)
    assert_no_selector "[role=option]"

    screen.document_picker.click
    screen.document_picker.send_keys("sheet")

    assert_field "Show", with: "sheet", enable_aria_label: true
    assert_selector "[role=option]", count: 1, text: "sheet.xlsx"
  end
end
