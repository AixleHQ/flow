# frozen_string_literal: true

require "test_helper"

class Http::RetryWaitTest < ActiveSupport::TestCase
  setup { @slept = [] }

  def wait(seconds) = Http::RetryWait.wait(seconds, sleeper: ->(slept) { @slept << slept })

  test "outside a web request it sleeps as long as it is asked" do
    assert wait(40)

    assert_equal [ 40 ], @slept
    assert_not Http::RetryWait.bounded?
  end

  test "a web request spends its budget, and a wait it cannot afford does not sleep" do
    Current.retry_wait_left = 5.0

    assert wait(3)
    assert_not wait(3)
    assert wait(2)
    assert_not wait(0.5)

    assert_equal [ 3, 2 ], @slept
    assert_in_delta 0.0, Current.retry_wait_left
    assert_predicate Http::RetryWait, :bounded?
  end
end
