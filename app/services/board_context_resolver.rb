# frozen_string_literal: true

class BoardContextResolver
  # The project a session's board tools work on: the project of the task its
  # workflow run is attached to, else the session's own.
  def self.project(session)
    task = session.step_run&.workflow_run&.board_task
    return task.project if task

    session.project
  end
end
