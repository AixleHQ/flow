# frozen_string_literal: true

require "test_helper"

class EmailTriggers::ReplyHtmlTest < ActiveSupport::TestCase
  def render(markdown) = Nokogiri::HTML5(EmailTriggers::ReplyHtml.render(markdown))

  test "a table, a bare URL and a line break keep their form" do
    html = render("| Item | Value |\n|---|---|\n| Price | ~$5M |\n\nSee https://example.com/x?a=1&b=2\nBest,")

    assert_equal [ "Item", "Value", "Price", "~$5M" ], html.css("th, td").map(&:text)
    assert_equal "https://example.com/x?a=1&b=2", html.at_css("p a")["href"]
    assert_equal 1, html.css("p br").size
  end

  test "HTML in the text is shown, never interpreted" do
    html = render("<script>alert(1)</script>\n\nHello <b onclick=\"x()\">you</b>\n\n<div style=\"display:none\">hidden</div>")

    assert_empty html.css("script, b, [onclick]")
    assert_includes html.text, "<div style=\"display:none\">hidden</div>"
  end

  test "only web and mail links stay links" do
    html = render("[a](javascript:alert(1)) [b](data:text/html,x) [c](/projects/1) [d](https://example.com) [e](mailto:a@example.com)")

    assert_equal [ "https://example.com", "mailto:a@example.com" ], html.css("a").map { |link| link["href"] }
    assert_equal "a b c d e", html.at_css("p").text
  end

  test "an image becomes a link, so opening the reply loads nothing" do
    html = render("![Chart](https://example.com/c.png) ![x](data:image/png;base64,AAAA) [![Logo](https://example.com/l.png)](https://example.com)")

    assert_empty html.css("img")
    assert_equal [ [ "Chart", "https://example.com/c.png" ], [ "Logo", "https://example.com" ] ],
                 html.css("a").map { |link| [ link.text, link["href"] ] }
  end
end
