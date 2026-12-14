# frozen_string_literal: true

module Web
  module Company
    # Who may withdraw a given template is decided on the record, in the controller.
    class TemplatesPolicy < ApplicationPolicy
      def index? = membership.present?
      def destroy? = membership.present? && !read_only?
    end
  end
end
