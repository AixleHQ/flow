# frozen_string_literal: true

module Pages
  # Which message of a page's conversation an answer or a further question belongs under
  # (docs/design/interactive-pages.md §6.5).
  module Threads
    module_function

    # @return [Integer, nil] the number of the message the thread hangs on; nil when `n`
    #   names no message of the current conversation
    def root(page, n)
      return nil if n.blank?

      page.messages.current_conversation(page).find_by(n: Integer(n, exception: false))&.thread_n
    end
  end
end
