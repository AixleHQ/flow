# frozen_string_literal: true

module ContextBuilders
  # Tells the agent which secrets and variables it may read, by NAME, and how to
  # read them. No value ever appears here — the context file is written into the
  # container and echoed into `context.log`, and the whole point of routing values
  # through `get_config_item` is that they are fetched on demand and audited.
  #
  # Without this section the tool is effectively invisible: an agent that does not
  # know `STRIPE_API_KEY` exists will ask a human to paste it, which is the
  # behaviour this feature exists to replace.
  class ConfigItems < Base
    def applicable?
      attached_items.any?
    end

    def build
      [ section(tag: "available-config-items", priority: :important, content: content) ]
    end

    private

    def attached_items
      @attached_items ||= begin
        ids = SessionConfigResolver.new(session).agent_readable_config_item_ids
        ids.present? ? ConfigItem.where(id: ids).order(:name).to_a : []
      end
    end

    def content
      lines = [ "## Secrets & Variables available to this session" ]
      lines << ""
      lines << "Call the `get_config_item` tool with a name below to read its value. " \
               "Never ask a person to paste one of these, and never hardcode a credential " \
               "into a workflow, a commit or a file."
      secret = attached_items.find(&:secret?)
      lines.concat(secret_rule(secret)) if secret
      lines << ""
      lines << "| Name | Type | Description |"
      lines << "|---|---|---|"
      attached_items.each do |item|
        lines << "| `#{item.name}` | #{item.item_type} | #{item.description.presence || '—'} |"
      end

      lines.join("\n")
    end

    # Ahead of the table, not after it: agents that had this as a closing paragraph still
    # posted fetched values into board comments.
    def secret_rule(example)
      [
        "",
        "### A secret's value never leaves the command that uses it",
        "",
        "Items marked **secret** are live credentials. Use a secret's value only inside the " \
        "command, request or tool call that authenticates with it. NEVER write it anywhere else:",
        "",
        "- not in a board task comment or a task description;",
        "- not in a pull request, a review, an issue or a tracker comment;",
        "- not in a chat message, a commit, a file in the workspace, an asset or a step output;",
        "- not in the terminal: do not echo it or print a variable that holds it.",
        "",
        "To refer to a secret in a report, a comment or a summary, write its name " \
        "(\"signed in with `#{example.name}`\"), never the value. Anything you post is stored in " \
        "plain text, shown to everyone with access to the project, and cannot be taken back."
      ]
    end
  end
end
