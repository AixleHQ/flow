# frozen_string_literal: true

require "test_helper"

class Agencies::SpansTest < ActiveSupport::TestCase
  def oct(day) = Date.new(2026, 10, day)

  test "within cuts each span to the range and leaves out the days between them" do
    spans = [ [ oct(1), oct(5) ], [ oct(10), nil ] ]

    assert_equal [ [ oct(3), oct(5) ], [ oct(10), oct(20) ] ], Agencies::Spans.within(spans, oct(3), oct(20))
  end

  test "within joins spans that share or touch a day" do
    spans = [ [ oct(1), oct(5) ], [ oct(5), oct(8) ], [ oct(9), oct(12) ] ]

    assert_equal [ [ oct(1), oct(12) ] ], Agencies::Spans.within(spans, oct(1), oct(31))
  end

  test "within is empty for a range between two spans, after the last one, or running backwards" do
    spans = [ [ oct(1), oct(5) ], [ oct(10), oct(12) ] ]

    assert_empty Agencies::Spans.within(spans, oct(6), oct(9))
    assert_empty Agencies::Spans.within(spans, oct(13), oct(20))
    assert_empty Agencies::Spans.within(spans, oct(4), oct(2))
  end
end
