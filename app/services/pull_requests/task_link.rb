# frozen_string_literal: true

module PullRequests
  # Links a pull request an agent opened through a pull_request_* tool to the board
  # task its run is bound to, as an ExternalResource of kind pull_request. The
  # identity is the one the triggers use (EventPipeline.external_resource), so a
  # later trigger event finds this link and does not make a second one.
  module TaskLink
    AGENT = "agent"
    TRIGGER = "trigger"

    module_function

    # Never raises: the pull request is already open, and a link that cannot be
    # written must not turn that into a failed tool call.
    def record(repository:, pull_request:, workflow_run:)
      task = workflow_run&.board_task
      return if task.nil? || pull_request.number.blank?

      link!(task, repository, number: pull_request.number, title: pull_request.title, url: pull_request.url,
                              workflow: workflow_run.workflow, workflow_run: workflow_run)
    rescue StandardError => e
      Rails.logger.warn("[PullRequests::TaskLink] #{e.class}: #{e.message}")
      nil
    end

    def link!(task, repository, number:, title:, url:, workflow:, workflow_run:)
      identity = EventPipeline.external_resource(repository, number, url)
      link = ExternalResource.find_or_initialize_by(
        board_task: task, kind: ExternalResource::PULL_REQUEST, provider: identity["provider"],
        instance: identity["instance"], external_id: identity["external_id"]
      )
      link.data = link.data.to_h.merge(
        "key" => identity["key"], "url" => identity["url"], "repository_id" => repository.id,
        "repository" => repository.full_name, "number" => number.to_s, "title" => title,
        "opened_by" => AGENT, "workflow_id" => workflow&.id, "workflow_name" => workflow&.name,
        "workflow_run_id" => workflow_run&.id
      ).compact
      link.save!
      link
    rescue ActiveRecord::RecordNotUnique
      retry
    end
  end
end
