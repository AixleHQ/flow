# frozen_string_literal: true

# SitePrism page object for a project's board (Projects/Board/BoardPage).
class BoardPage < SitePrism::Page
  set_url "/company/{company_slug}/projects/{project_id}/board"

  def card(title)
    find("a", text: title)
  end

  # Presses a card, moves the pointer `by` px down and releases it, with all three inputs
  # reaching the page before React has re-rendered for the drag: they queue behind a busy
  # main thread, as they do behind a slow render of a large board. The page then handles the
  # release before the drag overlay exists, so the click that ends the drag lands on the card.
  def flick(title, by:)
    rect = page.evaluate_script("arguments[0].getBoundingClientRect().toJSON()", card(title))
    x = rect["x"] + (rect["width"] / 2)
    y = rect["y"] + (rect["height"] / 2)
    client = page.driver.browser.page.client

    client.notify("Runtime.evaluate",
                  expression: "{ const end = performance.now() + 300; while (performance.now() < end); }")
    client.notify("Input.dispatchMouseEvent", type: "mousePressed", x: x, y: y, button: "left", buttons: 1,
                                              clickCount: 1)
    client.notify("Input.dispatchMouseEvent", type: "mouseMoved", x: x, y: y + by, button: "left", buttons: 1)
    client.notify("Input.dispatchMouseEvent", type: "mouseReleased", x: x, y: y + by, button: "left", buttons: 0,
                                              clickCount: 1)
  end
end
