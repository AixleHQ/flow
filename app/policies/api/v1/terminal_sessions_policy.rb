# frozen_string_literal: true

module Api
  module V1
    class TerminalSessionsPolicy < Api::V1::ApplicationPolicy
      def show? = true # reading one's own session is a read
      def terminal_log? = true # reading one's own session log is a read
      def chat? = true # the same log, read as a conversation
      def chat_message? = !read_only?
      def chat_stop? = !read_only?
      def create? = !read_only?
      def destroy? = !read_only?
      def finish? = !read_only?
      def suspend? = !read_only?
      def restore? = !read_only?
      def reset? = !read_only?
    end
  end
end
