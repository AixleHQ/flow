# frozen_string_literal: true

require "application_system_test_case"

# E2E: dropping a card on the board. dnd-kit swallows the click a drag ends with, but does not
# cancel it, and a card is a link: only a real browser shows whether that click reloads the page.
class BoardDragTest < ApplicationSystemTestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, :product_tour_finished, company: @company,
                                                          password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    board = create(:board, project: @project)
    column = create(:board_column, board: board, name: "To do")
    @tasks = [ "Wire up authentication", "Render dashboard charts" ].map do |title|
      create(:board_task, board: board, board_column: column, title: title)
    end
    LoginPage.new.tap(&:load).sign_in(@user.email, AuthHelper::TEST_PASSWORD)
    assert_current_path "/company/#{@company.slug}/projects", wait: 10
  end

  test "a card dropped before the board redraws stays on the board, and a click still opens a card" do
    board = BoardPage.new.tap { |p| p.load(company_slug: @company.slug, project_id: @project.id) }
    board.card("Wire up authentication")
    watch_document

    board.flick("Wire up authentication", by: 14)

    wait_for_script("sessionStorage.getItem('clicked') === '1'")
    page.evaluate_async_script("requestAnimationFrame(() => requestAnimationFrame(arguments[0]))")
    assert_nil page.evaluate_script("sessionStorage.getItem('unloaded')"), "the drop reloaded the page"
    assert_no_css "[role=dialog]"
    assert_no_current_path(/[?&]n=/)

    board.card("Render dashboard charts").click

    assert_current_path(/[?&]n=#{@tasks.second.number}\z/, wait: 5)
    assert_selector "[role=dialog]", text: "Render dashboard charts"
    assert_nil page.evaluate_script("sessionStorage.getItem('unloaded')"), "opening the card reloaded the page"
  end

  private

  # sessionStorage outlives a full page load in the tab, so it still tells after one.
  def watch_document
    page.execute_script(<<~JS)
      sessionStorage.clear();
      window.addEventListener("beforeunload", () => sessionStorage.setItem("unloaded", "1"));
      document.addEventListener("click", () => sessionStorage.setItem("clicked", "1"), { capture: true });
    JS
  end

  def wait_for_script(script, wait: 5)
    page.document.synchronize(wait) do
      raise Capybara::ExpectationNotMet, "timed out waiting for #{script}" unless page.evaluate_script(script)
    end
  end
end
