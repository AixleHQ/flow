# frozen_string_literal: true

# A page given to a session as an input (§6.5): read, or edit with `page_publish`.
class SessionPage < ApplicationRecord
  extend Enumerize

  belongs_to :terminal_session
  belongs_to :page

  enumerize :access, in: %i[read edit], default: :read, predicates: true
end
