# frozen_string_literal: true

module Web
  module Company
    # The company's shared pages (docs/design/interactive-pages.md §6.13): every member
    # who is the company's own, never an agency's person.
    class PagesPolicy < ApplicationPolicy
      def index? = membership.present? && !delegated?
      def open? = index?
    end
  end
end
