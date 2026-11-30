# frozen_string_literal: true

module Admin
  class TerminalSessionsController < Admin::ApplicationController
    self.reads_recorded = true

    def default_sorting_attribute
      :id
    end

    def default_sorting_direction
      :desc
    end
  end
end
