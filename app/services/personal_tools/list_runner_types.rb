# frozen_string_literal: true

module PersonalTools
  class ListRunnerTypes < Base
    tool do
      display_name "List Runner Types"
      description "List the runner types that can be created, with what each can do and the JSON Schema of its " \
                  "`config` (the container options, mounts, limits). Read this before create_runner or " \
                  "update_runner: it is the list of keys and the values each takes."
      audience :user
      tags :runners
      read_only
    end

    def execute
      success(runner_types: Runners::Interface.type_catalog)
    end
  end
end
