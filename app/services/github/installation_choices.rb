# frozen_string_literal: true

module Github
  # The installations GitHub listed for a person who is linking the App to a
  # project, held while they pick one on the project's Integrations page. The
  # list is the proof that they can see the one they pick: the code that
  # produced it is spent.
  module InstallationChoices
    TTL = 10.minutes

    module_function

    def store(user:, project:, installations:)
      Rails.cache.write(key(user, project), installations, expires_in: TTL)
    end

    def read(user:, project:)
      Rails.cache.read(key(user, project)) || []
    end

    def take(user:, project:)
      read(user: user, project: project).tap { Rails.cache.delete(key(user, project)) }
    end

    def key(user, project)
      "github_installation_choices:#{user.id}:#{project.id}"
    end
  end
end
