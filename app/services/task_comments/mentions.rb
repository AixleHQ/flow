# frozen_string_literal: true

module TaskComments
  # @mentions in task comments (docs/design/task-comment-mentions.md). A mention is written into
  # the body as a markdown link, `@[Ana Ruiz](user:12)` or `@[Design](team:3)`, so the stored text
  # still reads as a name wherever it is shown raw: to agents, in quotes, in activity. The client
  # renders the same grammar (MENTION_PATTERN in shared/lib/mentions.ts): change both together.
  module Mentions
    PATTERN = /@\[(?<label>[^\[\]\n]{1,100})\]\((?<kind>user|team):(?<id>[1-9]\d{0,17})\)/
    SYNTAX = "To ask a project member, write @[Their Name](user:<id>); to ask a team, @[Team name](team:<id>)."

    module_function

    # @return [Array<Array(String, Integer)>] each [kind, id] the body names, in order, once
    def scan(body)
      body.to_s.scan(PATTERN).map { |_label, kind, id| [ kind, id.to_i ] }.uniq
    end

    # The body with each mention as `@Name`, for text that is not rendered as markdown.
    def plain(body)
      body.to_s.gsub(PATTERN) { "@#{Regexp.last_match[:label]}" }
    end

    # Brings the comment's mentions in line with its body and tells each new person or team.
    # Only people who can open the project, and the project's own teams, are mentioned; a name
    # that is neither stays plain text. A person's own comment does not mention them; an agent's
    # comment, written under its run's person, may ask that person.
    # @return [Array<TaskCommentMention>] the mentions added
    def sync(comment, actor:, agent_name: nil)
      project = comment.board_task.board.project
      author_id = comment.author_id if comment.author_type.human?
      wanted = mentionable(project, scan(comment.body), author_id: author_id)
      current = comment.mentions.to_a
      current.reject { |mention| wanted.include?(mention.target) }.each(&:destroy!)

      known = current.map(&:target)
      added = (wanted - known).map do |kind, id|
        comment.mentions.create!(kind == "user" ? { user_id: id } : { project_team_id: id })
      end
      added.each do |mention|
        Notifications.publish("task.mentioned", subject: mention, project: project, actor: actor, agent_name: agent_name)
      end
      added
    end

    # A person's reply answers what its thread asked of them, or of a team they are on, before it.
    # A comment that starts a thread answers nothing, so a reply in one thread leaves another's
    # questions open. An agent's comment answers nothing: it speaks for a run, not for the person.
    def answer_by(comment)
      return unless comment.parent_id && comment.author_type.human? && comment.author

      thread = TaskComment.where(id: comment.parent_id).or(TaskComment.where(parent_id: comment.parent_id))
                          .where(created_at: ...comment.created_at).where.not(id: comment.id)
      TaskCommentMention.unanswered.waiting_on(comment.author_id).where(task_comment_id: thread.select(:id))
                        .find_each { |mention| mention.answer!(by: comment.author, resolution: "replied") }
    end

    def mentionable(project, targets, author_id:)
      user_ids = targets.filter_map { |kind, id| id if kind == "user" } - [ author_id ]
      team_ids = targets.filter_map { |kind, id| id if kind == "team" }
      people = user_ids.empty? ? Set.new : project.accessible_user_ids(user_ids)
      teams = team_ids.empty? ? [] : project.project_teams.where(id: team_ids).pluck(:id)

      targets.select { |kind, id| kind == "user" ? people.include?(id) : teams.include?(id) }
    end
    private_class_method :mentionable
  end
end
