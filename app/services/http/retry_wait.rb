# frozen_string_literal: true

module Http
  # Where a vendor client sleeps between retries of a throttled or failing read. A web
  # request holds one of the server's few threads, so it may spend only WEB_BUDGET
  # seconds in all sleeping (ProviderCallBudget sets it), and never past its
  # Http::Deadline; a job has no budget and waits as long as the provider asks.
  module RetryWait
    WEB_BUDGET = 5.0

    module_function

    # True when the sleep happened and the caller should retry; false when this web
    # request cannot afford it, and the caller reports the failure it already had.
    def wait(seconds, sleeper: Kernel.method(:sleep))
      left = Current.retry_wait_left
      return false if left && seconds > left
      return false if (time = Deadline.left) && seconds >= time

      Current.retry_wait_left = left - seconds if left
      sleeper.call(seconds)
      true
    end

    # Whether the current work is a web request that must not wait on a provider.
    def bounded? = !Current.retry_wait_left.nil?
  end
end
