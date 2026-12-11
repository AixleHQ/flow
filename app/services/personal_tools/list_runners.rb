# frozen_string_literal: true

module PersonalTools
  class ListRunners < Base
    include RunnerSupport

    tool do
      display_name "List Runners"
      description "List the runners a project can use (its own and the company's) or a company's own runners: " \
                  "type, status and reason, capabilities, machine counts, last seen and whether you can manage " \
                  "each. The id is what a step takes as runner_id. #{RunnerSupport::SCOPE_NOTE}"
      audience :user
      tags :runners
      read_only
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
    end

    def execute
      refusing do
        scope = runner_scope!
        authorize_runner!(scope, :index?)

        runners = readable_runners(scope).includes(:created_by, :environments, :integration).order(:name, :id)
        success(runners: runners.map { |runner| serialize_runner(runner, scope: scope) })
      end
    end
  end
end
