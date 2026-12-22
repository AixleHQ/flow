# frozen_string_literal: true

require "test_helper"

# Pages from the personal MCP server (docs/design/interactive-pages.md §6.6): a member
# makes a page, publishes its canvas from HTML or a folder, changes its settings and
# reads its password, as Flow's Pages section and page settings let them.
class PersonalMCPPagesTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user, interactive_pages_enabled: true)
    @step = create(:step, workflow: create(:workflow, scope: @project, name: "Support"), name: "Answer")
    @token = @user.regenerate_mcp_token!
  end

  test "create_page publishes HTML as version 1 of a page the caller owns, and returns its password" do
    page = payload(call_tool("create_page", project_id: @project.id, title: " Launch plan ", brief: "For the team",
                                            html: "<h1>Plan</h1>"))["page"]

    record = Page.find(page["id"])
    assert_equal [ "Launch plan", "For the team", @user, @user, 1, false ],
                 [ record.title, record.brief, record.owner, record.created_by, record.latest_version, record.chat_enabled? ]
    assert_equal [ "manual", [ "index.html" ] ], [ record.latest.source, record.latest.manifest.pluck("path") ]
    assert_equal [ record.password, record.link_with_password, record.url ],
                 page.values_at("password", "link_with_password", "url")
    assert_match %r{/company/#{@company.slug}/projects/#{@project.id}/pages/#{record.id}\z}, page["flow_url"]
  end

  test "create_page with no canvas and the chat on makes a chat page with or without a step" do
    bare = payload(call_tool("create_page", project_id: @project.id, title: "Ask us", chat_enabled: true))["page"]
    stepped = payload(call_tool("create_page", project_id: @project.id, title: "Support", chat_enabled: true,
                                               setup_step_id: @step.id))["page"]

    assert_equal [ 0, true, nil ], bare.values_at("latest_version", "chat_enabled", "setup_step_id")
    assert_equal [ true, @step.id, "Support › Answer" ], stepped.values_at("chat_enabled", "setup_step_id", "setup_step")
    assert_equal "person", Page.find(stepped["id"]).chat_enabled_via
  end

  test "a folder uploaded as a gzipped tar becomes the next version" do
    page = payload(call_tool("create_page", project_id: @project.id, title: "Site", html: "<p>v1</p>"))["page"]
    upload = payload(call_tool("create_page_upload", project_id: @project.id))
    assert_equal "PUT", upload["method"]
    put_bytes(upload["upload_url"], Pages::Bundle.from_files("index.html" => "<p>v2</p>", "app.js" => "go()"))

    published = payload(call_tool("publish_page_version", project_id: @project.id, page_id: page["id"],
                                                          upload_id: upload["upload_id"]))

    assert_equal 2, published["version"]
    assert_equal %w[app.js index.html], Page.find(page["id"]).latest.manifest.pluck("path").sort

    again = payload(call_tool("publish_page_version", project_id: @project.id, page_id: page["id"],
                                                      html: "<p>v1</p>"))
    assert_equal 3, again["version"]
    same = payload(call_tool("publish_page_version", project_id: @project.id, page_id: page["id"],
                                                     html: "<p>v1</p>"))
    assert_equal [ 3, true ], same.values_at("version", "unchanged")
  end

  test "canvas content that is not a page is refused, and no page is left behind" do
    upload = payload(call_tool("create_page_upload", project_id: @project.id))
    put_bytes(upload["upload_url"], Pages::Bundle.from_files("readme.md" => "no index"))

    body = call_tool("create_page", project_id: @project.id, title: "Broken", upload_id: upload["upload_id"])

    assert tool_error?(body)
    assert_match(/needs an index.html/, text(body))
    assert_not Page.exists?(title: "Broken")

    both = call_tool("create_page", project_id: @project.id, title: "Both", html: "<p/>", upload_id: "x")
    assert_match(/not both/, text(both))
    early = payload(call_tool("create_page_upload", project_id: @project.id))
    missing = call_tool("create_page", project_id: @project.id, title: "Early", upload_id: early["upload_id"])
    assert_match(/PUT the file to its upload_url first/, text(missing))
  end

  test "an upload_id is spent only in its project, by its user" do
    other = create(:project, company: @company, owner: @user, interactive_pages_enabled: true)
    upload = payload(call_tool("create_page_upload", project_id: other.id))
    put_bytes(upload["upload_url"], Pages::Bundle.from_files("index.html" => "<p/>"))

    body = call_tool("create_page", project_id: @project.id, title: "Elsewhere", upload_id: upload["upload_id"])

    assert_match(/another project or user/, text(body))
  end

  test "update_page changes the settings, turns the chat on as the caller, and drops the step with null" do
    page = create(:page, :published, project: @project, owner: create(:user, company: @company),
                                     setup_step: @step, title: "Old")
    old_password = page.password

    updated = payload(call_tool("update_page", project_id: @project.id, page_id: page.id, title: "New",
                                               chat_enabled: true, setup_step_id: nil, suspend_after_minutes: 60,
                                               regenerate_password: true))["page"]

    page.reload
    assert_equal [ "New", true, @user, nil, 60 ],
                 [ page.title, page.chat_enabled?, page.owner, page.setup_step, page.suspend_after_minutes ]
    assert_not_equal old_password, page.password
    assert_equal page.password, updated["password"]

    off = payload(call_tool("update_page", project_id: @project.id, page_id: page.id, state: "off"))["page"]
    assert_equal [ "off", false ], off.values_at("state", "live")
    refused = call_tool("update_page", project_id: @project.id, page_id: page.id, suspend_after_minutes: 5)
    assert tool_error?(refused)
  end

  test "create_page and update_page set when the page expires, or that it never does" do
    travel_to Time.utc(2026, 3, 10, 12) do
      page = payload(call_tool("create_page", project_id: @project.id, title: "Review", expires_at: "2026-03-15"))["page"]
      assert_equal "2026-03-15T23:59:59Z", page["expires_at"]

      forever = payload(call_tool("update_page", project_id: @project.id, page_id: page["id"], expires_at: "never"))["page"]
      assert_nil forever["expires_at"]
      assert forever["live"]

      refused = call_tool("update_page", project_id: @project.id, page_id: page["id"], expires_at: "2026-03-01")
      assert_match(/must be in the future/, refused.to_json)
      assert_nil Page.find(page["id"]).expires_at
    end
  end

  test "update_page shares the page with the company" do
    page = create(:page, :published, project: @project, owner: @user)

    row = payload(call_tool("update_page", project_id: @project.id, page_id: page.id, shared_with_company: true))["page"]

    assert row["shared_with_company"]
    assert page.reload.shared_with_company?
  end

  test "update_page makes the page open in Flow only, and no tool returns its password then" do
    page = create(:page, :published, project: @project, owner: @user)

    row = payload(call_tool("update_page", project_id: @project.id, page_id: page.id, password_access: false))["page"]

    assert_equal [ false, nil, nil ], row.values_at("password_access", "password", "link_with_password")
    assert_match %r{/pages/#{page.id}\z}, row["flow_url"]
    again = payload(call_tool("update_page", project_id: @project.id, page_id: page.id, password_access: true))["page"]
    assert_equal page.reload.password, again["password"]
  end

  test "get_page returns the page with its password" do
    page = create(:page, :published, project: @project, owner: @user)

    row = payload(call_tool("get_page", project_id: @project.id, page_id: page.id))["page"]

    assert_equal [ page.id, page.password, page.link_with_password ], row.values_at("id", "password", "link_with_password")
  end

  test "a viewer cannot make or change pages, nor read a password; pages off for the project refuse" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company,
                                                           email: "client-#{SecureRandom.hex(3)}@external.com")
    @project.add_collaborator(viewer)
    page = create(:page, project: @project, owner: @user)
    token = viewer.regenerate_mcp_token!

    %w[create_page get_page update_page].each do |tool|
      body = call_tool(tool, project_id: @project.id, page_id: page.id, title: "X", token: token)
      assert_match(/Not allowed/, text(body), tool)
    end

    @project.update!(interactive_pages_enabled: false)
    off = call_tool("create_page", project_id: @project.id, title: "X")
    assert_match(/off for this project/, text(off))
  end

  test "a page of another project, or a step of another project, is not found" do
    stranger = create(:page)
    foreign_step = create(:step)

    assert tool_error?(call_tool("get_page", project_id: @project.id, page_id: stranger.id))
    body = call_tool("create_page", project_id: @project.id, title: "X", setup_step_id: foreign_step.id)
    assert_match(/not a step of a live workflow/, text(body))
  end

  test "the Aixle Builder is not given the tools that hand out a page's password" do
    served = Tools::BuilderToolset.definitions.map { |d| d.name.to_s }

    assert_empty %w[create_page create_page_upload publish_page_version update_page get_page] & served
    assert_includes served, "list_pages"
  end

  private

  def call_tool(name, token: @token, **args)
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{token}" }
    response.parsed_body
  end

  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")
  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def tool_error?(body) = body.dig("result", "isError")

  # Test storage cannot sign uploads, so the URL is the dev/test stand-in, which
  # takes the object key in its path. Writing to that key is what the PUT does.
  def put_bytes(url, bytes)
    key = URI(url).path.split("/api/v1/assets/upload/").last
    Shrine.storages[:cache].upload(StringIO.new(bytes), key.delete_prefix("cache/"))
  end
end
