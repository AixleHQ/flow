# frozen_string_literal: true

require "test_helper"

module InternalTools
  class PageToolsTest < ActiveSupport::TestCase
    include ActionMailer::TestHelper
    include ActiveJob::TestHelper

    setup do
      @runtime = stub_container_runtime
      @company = create(:company)
      @owner = create(:user, company: @company, name: "Dana Kim")
      @project = create(:project, company: @company, owner: @owner)
      board = create(:board, project: @project)
      @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
      @workflow = create(:workflow, scope: @project)
      @step = create(:step, workflow: @workflow, name: "Draft plan")
      @run = create(:workflow_run, workflow: @workflow, project: @project, user: @owner, board_task: @task)
      @step_run = create(:step_run, workflow_run: @run, step: @step)
      @session = create(:terminal_session, :agent_session, :running, user: @owner, project: @project,
                                                                     mode: "non_interactive", initial_prompt: "go")
      @step_run.update!(terminal_session: @session)
      @session.reload
    end

    teardown { cleanup_runtime_overrides }

    def call(tool, session: @session, **params)
      tool.new(params: params, session: TerminalSession.find(session.id)).execute
    end

    def payload(result)
      assert_equal 0, result[:exit_code], result[:stderr]
      JSON.parse(result[:stdout])
    end

    # The container packs the folder into an archive it names itself; the fake puts the
    # folder's tarball there when the pack runs.
    def serve_folder(files)
      tarball = Pages::Bundle.from_files(files)
      @runtime.on_next_exec("-czf") do
        archive = @runtime.execs.last.last[%r{/tmp/\.flow-page-\h+\.tar\.gz}]
        @runtime.fs[archive] = tarball
      end
    end

    def page_agent_session(page)
      create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: "interactive",
                                                          metadata: { "page_id" => page.id })
    end

    # == page_create ==

    test "page_create publishes a folder as version 1 of a new page of the run, and never returns its password" do
      serve_folder("index.html" => "<h1>Plan</h1>", "app.js" => "draw()")

      result = call(PageCreate, title: " Launch plan ", folder: "/workspace/outputs/design", brief: "For the team")

      data = payload(result)
      page = Page.find_by!(public_id: data["page_id"])
      assert_equal [ "Launch plan", "For the team", 1 ], [ page.title, page.brief, page.latest_version ]
      assert_equal [ @owner, @owner, @session, @step_run, @run, @task, @step ],
                   [ page.owner, page.created_by, page.author_session, page.author_step_run, page.workflow_run,
                     page.board_task, page.setup_step ]
      assert_equal({ "page_id" => page.public_id, "title" => "Launch plan", "url" => page.url,
                     "flow_url" => FlowLinks.page(page), "task_url" => FlowLinks.task(@task),
                     "run_url" => FlowLinks.run(@run), "version" => 1,
                     "path" => "/workspace/pages/#{page.public_id}/content",
                     "expires_at" => page.expires_at.iso8601, "shared_with_company" => false }, data)
      assert_not_includes result[:stdout], page.password
      version = page.latest
      assert_equal [ "create", %w[app.js index.html] ], [ version.source, version.manifest.pluck("path").sort ]
      assert ::Shrine.storages[:store].exists?(version.file_key("index.html"))
      assert ::Shrine.storages[:store].exists?(version.bundle_key)
      assert_equal "edit", SessionPage.find_by!(terminal_session: @session, page: page).access
      assert(@runtime.execs.any? { |cmd| Array(cmd).join(" ").include?("cp -a /workspace/outputs/design/.") })
    end

    test "page_create without a folder makes a page with no canvas" do
      data = payload(call(PageCreate, title: "Ask the handbook"))

      page = Page.find_by!(public_id: data["page_id"])
      assert_equal [ 0, 0 ], [ page.latest_version, page.versions.count ]
      assert_equal 0, data["version"]
      assert_equal "edit", SessionPage.find_by!(terminal_session: @session, page: page).access
      assert_not(@runtime.execs.any? { |cmd| Array(cmd).join(" ").include?("cp -a") })
    end

    test "page_create sets the expiry it is given, and the default without one" do
      travel_to Time.utc(2026, 3, 10, 12) do
        dated = payload(call(PageCreate, title: "Client report", expires_at: "2026-06-30"))
        unspecified = payload(call(PageCreate, title: "Draft", expires_at: nil))

        assert_equal "2026-06-30T23:59:59Z", dated["expires_at"]
        assert_equal Settings.pages.expiry_days.to_i.days.from_now.iso8601, unspecified["expires_at"]
        assert_nil payload(call(PageCreate, title: "Handbook", expires_at: "never"))["expires_at"]
        assert_no_difference -> { Page.count } do
          assert_match(/must be a day/, call(PageCreate, title: "Plan", expires_at: "soon")[:stderr])
        end
      end
    end

    test "page_create shares the page with the company when it is asked to" do
      data = payload(call(PageCreate, title: "Weekly report", shared_with_company: true))

      assert data["shared_with_company"]
      assert_equal [ data["page_id"] ], Page.shared_with(@company).pluck(:public_id)
    end

    test "page_create refuses a folder outside the workspace or one without an index.html, and leaves no page" do
      outside = call(PageCreate, title: "Plan", folder: "/etc")
      assert_equal "The folder must be inside /workspace", outside[:stderr]

      serve_folder("readme.md" => "no page here")
      no_index = call(PageCreate, title: "Plan", folder: "outputs/design")
      assert_equal "The folder needs an index.html at its top", no_index[:stderr]

      assert_equal 0, Page.count
    end

    test "page_create is refused without a pages domain, and needs a title" do
      assert_equal "title is required", call(PageCreate, title: " ", folder: "outputs")[:stderr]

      Settings.pages.stubs(:domain).returns("")

      assert_equal Pages::Availability::REFUSAL,
                   call(PageCreate, title: "Plan", folder: "outputs")[:stderr]
    end

    # == page_publish ==

    test "page_publish publishes the page's content folder as its next version" do
      page = create(:page, :published, project: @project)
      create(:session_page, page: page, terminal_session: @session, access: "edit")
      serve_folder("index.html" => "<h1>v2</h1>")

      data = payload(call(PagePublish, page_id: page.public_id.upcase))

      assert_equal 2, data["version"]
      assert_equal [ 2, "publish", @session ], [ page.reload.latest_version, page.latest.source, page.latest.created_by_session ]
      assert(@runtime.execs.any? { |cmd| Array(cmd).join(" ").include?("-C /workspace/pages/#{page.public_id}/content") })
    end

    test "page_publish names every document it published" do
      page = create(:page, :published, project: @project)
      create(:session_page, page: page, terminal_session: @session, access: "edit")
      documents = (1..22).map { |i| format("documents/extra-%02d.csv", i) }
      serve_folder({ "index.html" => "<h1>v2</h1>" }.merge(documents.index_with("a,b\n")))

      assert_equal documents, payload(call(PagePublish, page_id: page.public_id))["documents"]
    end

    test "page_publish of the same files as the latest version makes no new version" do
      page = create(:page, :published, project: @project)
      create(:session_page, page: page, terminal_session: @session, access: "edit")
      serve_folder("index.html" => "<h1>v2</h1>")
      assert_equal 2, payload(call(PagePublish, page_id: page.public_id))["version"]

      serve_folder("index.html" => "<h1>v2</h1>")
      data = payload(call(PagePublish, page_id: page.public_id))

      assert_equal [ 2, true ], data.values_at("version", "unchanged")
      assert_equal 2, page.reload.versions.count
    end

    test "page_publish shares the page with the company, keeps that when not told, and stops it" do
      page = create(:page, :published, project: @project)
      create(:session_page, page: page, terminal_session: @session, access: "edit")

      shared = [ { shared_with_company: true }, {}, { shared_with_company: false } ].map do |params|
        serve_folder("index.html" => "<h1>Week 12</h1>")
        data = payload(call(PagePublish, page_id: page.public_id, **params))
        assert_equal page.reload.shared_with_company?, data["shared_with_company"]
        data["shared_with_company"]
      end

      assert_equal [ true, true, false ], shared
    end

    test "page_publish does not let a page's own agent change who sees it" do
      page = create(:page, :published, project: @project)

      result = call(PagePublish, session: page_agent_session(page), page_id: page.public_id, shared_with_company: true)

      assert_equal PagePublish::SHARING_REFUSAL, result[:stderr]
      assert_equal [ false, 1 ], [ page.reload.shared_with_company?, page.latest_version ]
    end

    test "page_publish reaches only a live page of this project the session may edit, or the agent's own page" do
      readable = create(:page, :published, project: @project)
      create(:session_page, page: readable, terminal_session: @session, access: "read")
      foreign = create(:page, :published)
      paused = create(:page, :published, :paused, project: @project)
      create(:session_page, page: paused, terminal_session: @session, access: "edit")

      [ readable, foreign, paused ].each do |page|
        assert_equal "No page with that id that this session can edit", call(PagePublish, page_id: page.public_id)[:stderr]
      end

      own = create(:page, :published, project: @project)
      serve_folder("index.html" => "<h1>mine</h1>")
      assert_equal 2, payload(call(PagePublish, session: page_agent_session(own), page_id: own.public_id))["version"]
    end

    # == page_reply ==

    test "page_reply answers what the agent was given and lets the next messages through" do
      page = create(:page, :published, project: @project, chat_enabled: true, session_failures: 1)
      delivered = create(:page_message, :delivered, page: page)
      page.update!(message_seq: delivered.n)

      result = nil
      assert_enqueued_with(job: Pages::DeliveryJob, args: [ "messages", page.id, 0 ]) do
        result = call(PageReply, session: page_agent_session(page), text: " Here is **Q3**. ")
      end

      reply = page.messages.find_by!(role: "agent")
      assert_equal({ "n" => reply.n }, payload(result))
      assert_equal [ "Here is **Q3**.", "answered", nil ], [ reply.body, reply.state, reply.canvas_version ]
      assert_equal "answered", delivered.reload.state
      assert_equal 0, page.reload.session_failures
    end

    test "page_reply answers one message on its own when several wait, and names one that is not there" do
      page = create(:page, :published, project: @project, chat_enabled: true)
      first, second = create_list(:page_message, 2, :delivered, page: page)
      page.update!(message_seq: second.n)
      agent = page_agent_session(page)

      reply = page.messages.find_by!(n: payload(call(PageReply, session: agent, text: "Because", reply_to: second.n))["n"])

      assert_equal [ second.n, "delivered", "answered" ], [ reply.reply_to_n, first.reload.state, second.reload.state ]
      assert_equal "There is no message 99 to answer", call(PageReply, session: agent, text: "Hm", reply_to: 99)[:stderr]
    end

    test "page_reply with canvas publishes the content folder with the reply" do
      page = create(:page, :published, project: @project, chat_enabled: true)
      serve_folder("index.html" => "<h1>Q3 added</h1>")

      data = payload(call(PageReply, session: page_agent_session(page), text: "Added Q3", canvas: "true"))

      assert_equal 2, data["version"]
      assert_equal [ 2, "reply" ], [ page.messages.find_by!(role: "agent").canvas_version, page.reload.latest.source ]
    end

    test "page_reply with an unchanged canvas answers in the chat and makes no version" do
      page = create(:page, :published, project: @project, chat_enabled: true)
      agent = page_agent_session(page)
      serve_folder("index.html" => "<h1>Q3 added</h1>")
      payload(call(PageReply, session: agent, text: "Added Q3", canvas: "true"))

      serve_folder("index.html" => "<h1>Q3 added</h1>")
      data = payload(call(PageReply, session: agent, text: "Q3 is the third quarter", canvas: "true"))

      assert_nil data["version"]
      assert data["canvas_unchanged"]
      assert_nil page.messages.find_by!(body: "Q3 is the third quarter").canvas_version
      assert_equal 2, page.reload.latest_version
    end

    test "page_reply opens the App tab and closes it again, and leaves it be when app is not given" do
      page = create(:page, :published, project: @project, chat_enabled: true)
      agent = page_agent_session(page)

      payload(call(PageReply, session: agent, text: "Plannotator is open in the App tab", app: true))
      assert page.reload.app_open?
      payload(call(PageReply, session: agent, text: "Revised"))
      assert page.reload.app_open?
      payload(call(PageReply, session: agent, text: "Approved", app: false))
      assert_not page.reload.app_open?
    end

    test "page_reply opens the App tab without a word in the chat when it is given no text" do
      page = create(:page, project: @project, chat_enabled: true)
      agent = page_agent_session(page)

      assert_equal({ "app" => true }, payload(call(PageReply, session: agent, app: true)))

      assert page.reload.app_open?
      assert_not page.messages.exists?
      assert_equal "text is required", call(PageReply, session: agent, app: true, canvas: true)[:stderr]
    end

    test "page_reply reloads the App tab everywhere it is open, opening it where it is closed" do
      page = create(:page, :published, project: @project, chat_enabled: true)
      agent = page_agent_session(page)

      assert_equal({ "app" => true, "reloaded" => true }, payload(call(PageReply, session: agent, reload_app: true)))
      assert page.reload.app_open?
      assert_equal 1, page.app_generation

      payload(call(PageReply, session: agent, text: "Round 2 is open", reload_app: true))
      assert_equal 2, page.reload.app_generation
      payload(call(PageReply, session: agent, text: "Noted", app: true))
      assert_equal 2, page.reload.app_generation
      assert_equal "reload_app opens the App tab: leave app out", call(PageReply, session: agent, reload_app: true, app: false)[:stderr]
      assert page.reload.app_open?
    end

    test "page_reply refuses a session that is no page's agent, a page no longer live, and a bad reply" do
      page = create(:page, :published, project: @project, chat_enabled: true)
      agent = page_agent_session(page)

      assert_equal "This session is not a page's agent", call(PageReply, text: "hi")[:stderr]
      assert_equal "text is required", call(PageReply, session: agent, text: "  ")[:stderr]
      assert_match(/too long/, call(PageReply, session: agent, text: "a" * (PageMessage::REPLY_MAX_BYTES + 1))[:stderr])
      serve_folder("notes.txt" => "no index")
      assert_match(/\AThe canvas was not published: The folder needs an index.html/,
                   call(PageReply, session: agent, text: "Done", canvas: true)[:stderr])
      page.update!(state: "off")
      assert_equal "The page is not live", call(PageReply, session: agent, text: "hi")[:stderr]
      assert_not page.messages.exists?(role: "agent")
    end

    # == page_chat_enable ==

    test "page_chat_enable turns chat on for a page this run made, with this step's setup, run as the run's owner" do
      page = create(:page, :published, project: @project, workflow_run: @run, title: "Launch plan")

      data = nil
      assert_enqueued_email_with PageMailer, :chat_enabled, args: [ page.id, @step.id ] do
        data = payload(call(PageChatEnable, page_id: page.public_id))
      end

      assert data["chat"]
      page.reload
      assert_equal [ true, "step", @step, @owner ], [ page.chat_enabled?, page.chat_enabled_via, page.setup_step, page.owner ]
      activity = BoardActivity.find_by!(board_task: @task, event_type: "page_chat_enabled")
      assert_equal "Draft plan", activity.metadata["step_name"]
    end

    test "page_chat_enable refuses a page this run did not make and cannot edit" do
      other = create(:page, :published, project: @project)
      assert_equal "No page with that id that this session can edit", call(PageChatEnable, page_id: other.public_id)[:stderr]
      assert_not other.reload.chat_enabled?
    end

    test "page_chat_enable is refused in a test run of a draft" do
      draft = create(:workflow, scope: @project, draft_of: @workflow)
      @run.update!(workflow: draft)
      page = create(:page, :published, project: @project, workflow_run: @run)

      assert_equal "A test run of a draft cannot turn a page's chat on", call(PageChatEnable, page_id: page.public_id)[:stderr]
    end
  end
end
