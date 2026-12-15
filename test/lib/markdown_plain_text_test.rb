# frozen_string_literal: true

require "test_helper"

class MarkdownPlainTextTest < ActiveSupport::TestCase
  def plain(text) = MarkdownPlainText.strip(text).squish

  test "drops emphasis, code and link markup and keeps the words" do
    assert_equal "Approve the budget for Q3 by Friday, see the sheet and run make check.",
                 plain("Approve **the budget** for _Q3_ by *Friday*, see [the sheet](https://x.test/s) and run `make check`.")
    assert_equal "old new", plain("~~old~~ new")
  end

  test "drops block markers: headings, quotes, lists, rules and code fences" do
    text = <<~MD
      ## Plan
      > quoted line
      - [x] first
      2. second
      ---
      ```ruby
      puts 1
      ```
    MD
    assert_equal "Plan quoted line first second puts 1", plain(text)
  end

  test "a table reads as its cells" do
    assert_equal "Name Owner Ana Design", plain("| Name | Owner |\n|---|:---:|\n| Ana | Design |")
  end

  test "leaves words that only look like markup" do
    assert_equal "snake_case_name 2 * 3 * 4 a*b*c", plain("snake_case_name 2 * 3 * 4 a*b*c")
    assert_equal "*not italic*", plain("\\*not italic\\*")
  end
end
