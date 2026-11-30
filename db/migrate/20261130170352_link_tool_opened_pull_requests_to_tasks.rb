# frozen_string_literal: true

# A pull request opened through a pull_request_* tool is now linked to the board task
# its run is bound to (PullRequests::TaskLink). This links the ones opened before:
# every succeeded `create` in pull_request_operations whose run belongs to a task,
# whatever the provider. The identity is the one PullRequests::EventPipeline gives a
# pull request (provider, host of the clone URL, repository key and number), so a
# trigger event finds the same link. Running it again adds nothing.
class LinkToolOpenedPullRequestsToTasks < ActiveRecord::Migration[8.1]
  class Operation < ActiveRecord::Base
    self.table_name = "pull_request_operations"
  end

  class Run < ActiveRecord::Base
    self.table_name = "workflow_runs"
  end

  class Flow < ActiveRecord::Base
    self.table_name = "workflows"
  end

  class Repo < ActiveRecord::Base
    self.table_name = "repositories"
  end

  class Connection < ActiveRecord::Base
    self.table_name = "integrations"
  end

  class Link < ActiveRecord::Base
    self.table_name = "external_resources"
  end

  def up
    created = 0
    Operation.where(operation: "create", state: "succeeded").where.not(workflow_run_id: nil).order(:id).find_each do |operation|
      run = Run.find_by(id: operation.workflow_run_id)
      next if run.nil? || run.board_task_id.nil?

      created += 1 if link(operation, run)
    end
    say "Linked #{created} tool-opened pull requests to their tasks"
  end

  def down
    # The links stay: they are a record of what an agent opened.
  end

  private

  def link(operation, run)
    repository = Repo.find_by(id: operation.repository_id)
    integration = Connection.find_by(id: operation.integration_id)
    result = operation.result.to_h
    pull_request = (result["pull_request"] || result).to_h
    number = (operation.pull_request_number.presence || pull_request["number"]).to_s
    return if repository.nil? || integration.nil? || number.blank?

    provider = integration.provider.to_s
    key = repository.external_id.presence || repository.full_name.to_s.downcase
    url = pull_request["url"].presence || pull_request["web_url"].presence
    workflow = Flow.find_by(id: operation.workflow_id || run.workflow_id)
    attributes = { board_task_id: run.board_task_id, kind: "pull_request", provider: provider,
                   instance: host(repository.clone_url, provider), external_id: "#{key}##{number}" }
    return false if Link.exists?(attributes)

    now = Time.current
    identity = { "key" => "#{repository.full_name}##{number}", "url" => url }
    Link.create!(attributes.merge(
      created_at: now, updated_at: now,
      data: PullRequests::TaskLink.data(
        identity: identity, repository_id: repository.id, repository: repository.full_name, number: number,
        title: pull_request["title"], opened_by: PullRequests::TaskLink::AGENT, workflow_id: workflow&.id,
        workflow_name: workflow&.name, workflow_run_id: run.id
      )
    ))
    true
  end

  def host(clone_url, fallback)
    URI.parse(clone_url.to_s).host.presence || fallback
  rescue URI::InvalidURIError
    fallback
  end
end
