# frozen_string_literal: true

module Admin
  class WorkflowRunAssetsController < Admin::ApplicationController
    self.reads_recorded = true

    def default_sorting_attribute
      :id
    end

    def default_sorting_direction
      :desc
    end
  end
end
