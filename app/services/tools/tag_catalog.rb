# frozen_string_literal: true

module Tools
  # Single source of truth for how tool tags present in the UI tool pickers
  # (workflow Base Resources + the step session editor).
  #
  # Each entry declares, per tag:
  # - label:      human-readable name shown in the picker
  # - ui_visible: whether the picker offers this tag. A visible tag becomes a
  #               picker SECTION ("Board management", "Slack"): its header
  #               attaches every session tool carrying the tag in one click, and
  #               the tools under it can each be attached on their own. Hidden
  #               tags stay out of the picker entirely: they are plumbing or are
  #               surfaced through a managed server.
  #
  # A tag not listed here is treated as hidden. A user_attachable session tool
  # that matches no visible tag falls through to the picker's ungrouped list.
  #
  # A tool must not carry two visible tags — it would appear under two picker
  # sections whose headers fight over the same ids (asserted in
  # Tools::RegistryTest).
  module TagCatalog
    Entry = Struct.new(:tag, :label, :ui_visible, keyword_init: true)

    ENTRIES = [
      Entry.new(tag: :board, label: "Board management", ui_visible: true),
      Entry.new(tag: :tracker, label: "Task trackers", ui_visible: true),
      Entry.new(tag: :chat, label: "Chat (Slack and Teams)", ui_visible: true),
      Entry.new(tag: :email, label: "Email", ui_visible: true),
      Entry.new(tag: :coder, label: "Coder", ui_visible: true),
      Entry.new(tag: :github_identity, label: "GitHub as a user", ui_visible: true),
      Entry.new(tag: :gitlab_identity, label: "GitLab as a user", ui_visible: true),
      Entry.new(tag: :bitbucket_identity, label: "Bitbucket as a user", ui_visible: true),
      Entry.new(tag: :google_identity, label: "Google as a user", ui_visible: true),
      # Chosen like any other tools. The section stays hidden until the project
      # has an Azure DevOps connection (requires_integration). Azure Boards work
      # items are reached through the :tracker tools.
      Entry.new(tag: :azure_devops, label: "Azure DevOps", ui_visible: true),
      # Chosen like any other tools: a workflow or a step attaches or removes the set.
      Entry.new(tag: :pull_requests, label: "Pull requests", ui_visible: true),
      Entry.new(tag: :assets, label: "Assets", ui_visible: true),
      # Pages on the pages domain, their chat and their reviews
      # (docs/design/interactive-pages.md). page_reply and page_publish are served
      # by injection, never picked.
      Entry.new(tag: :pages, label: "Pages", ui_visible: true),
      # Read-only supervision of the OTHER sessions in the project. Its own tag
      # rather than the personal server's :sessions, so a user-audience tool can
      # never be resolved into a picker group.
      Entry.new(tag: :session_supervision, label: "Session supervision", ui_visible: true),
      # Read-only history of the project's board for process reviews: the activity
      # feed, a task's Analytics and its workflow runs.
      Entry.new(tag: :board_supervision, label: "Board supervision", ui_visible: true),
      # Umbrella over every messaging tool. The picker groups them as :chat, so
      # this one stays hidden — otherwise every one of them would be offered twice.
      Entry.new(tag: :messaging, label: "Messaging", ui_visible: false),
      Entry.new(tag: :workflow_control, label: "Workflow control", ui_visible: false),
      Entry.new(tag: :async_results, label: "Async results", ui_visible: false),
      Entry.new(tag: :session_lifecycle, label: "Session lifecycle", ui_visible: false),
      Entry.new(tag: :repositories, label: "Repositories", ui_visible: false)
    ].freeze

    BY_TAG = ENTRIES.index_by(&:tag).freeze

    class << self
      def entry(tag)
        BY_TAG[tag.to_sym]
      end

      def label(tag)
        entry(tag)&.label || tag.to_s.humanize
      end

      def ui_visible?(tag)
        entry(tag)&.ui_visible || false
      end

      # Ordered, UI-facing entries — one picker group each.
      def ui_entries
        ENTRIES.select(&:ui_visible)
      end
    end
  end
end
