# frozen_string_literal: true

require "test_helper"

# Managing a custom tool's files and config items from the personal MCP
# server. A binary never travels in tool arguments: create_tool_file_upload
# hands out a storage slot, the caller PUTs to it, and the upload_id goes into
# create_custom_tool's or update_custom_tool's `files`.
class PersonalMCPCustomToolFilesTest < ActionDispatch::IntegrationTest
  ELF = "\x7FELF\x02\x01\x01\x00#{"\x00" * 56}".b

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @token = @user.regenerate_mcp_token!
  end

  test "a tool is created with a binary, a script and the config item it needs, and reads back in full" do
    create(:config_item, scope: @project, name: "REPORT_API_KEY")
    upload = upload_binary("/workspace/report")

    created = payload(call_tool("create_custom_tool",
                                project_id: @project.id, name: "time_report", display_name: "Time report",
                                docker_image: "alpine:3.22", command: "/workspace/report",
                                required_config_items: [ "REPORT_API_KEY" ],
                                files: [ { path: "/workspace/report", upload_id: upload["upload_id"] },
                                         { path: "/workspace/run.sh", content: "#!/bin/sh\nexec /workspace/report\n" } ]))

    read = payload(call_tool("get_custom_tool", project_id: @project.id, tool_id: created["id"]))
    assert_equal "/workspace/report", read["command"]
    assert_equal [ "REPORT_API_KEY" ], read["required_config_items"]
    assert_empty read["missing_config_items"]
    assert read["digest_intact"]
    binary, script = read["files"]
    assert_equal({ "path" => "/workspace/report", "binary" => true, "size" => ELF.bytesize,
                   "sha256" => Digest::SHA256.hexdigest(ELF) }, binary.except("mime_type"))
    assert_equal "#!/bin/sh\nexec /workspace/report\n", script["content"]

    stored = Tool.find(created["id"]).tool_files.find_by!(path: "/workspace/report")
    assert_equal ELF, stored.file.read
    assert_equal "store", stored.file.storage_key.to_s
  end

  test "an update replaces the files it names, removes the ones marked and keeps the rest" do
    tool = create_tool(files: [ { path: "/workspace/report", content: "old" },
                                { path: "/workspace/README", content: "kept" },
                                { path: "/workspace/stale.sh", content: "gone" } ])
    version = payload(call_tool("get_custom_tool", project_id: @project.id, tool_id: tool.id))["current_version_number"]
    upload = upload_binary("/workspace/report")

    updated = payload(call_tool("update_custom_tool",
                                project_id: @project.id, tool_id: tool.id, base_version: version,
                                files: [ { path: "/workspace/report", upload_id: upload["upload_id"] },
                                         { path: "/workspace/stale.sh", remove: true } ]))

    assert_equal [ "files" ], updated["updated_fields"]
    assert_operator updated["current_version_number"], :>, version
    files = tool.reload.tool_files.index_by(&:path)
    assert_equal %w[/workspace/README /workspace/report], files.keys.sort
    assert files["/workspace/report"].binary?
    assert_nil files["/workspace/report"].content
    assert_equal "kept", files["/workspace/README"].content
  end

  test "a binary is replaced by text and the required config items by a new list" do
    tool = create_tool(files: [ { path: "/workspace/report", upload_id: upload_binary("/workspace/report")["upload_id"] } ])

    script = "#!/bin/sh\necho hi\n"

    call_tool("update_custom_tool", project_id: @project.id, tool_id: tool.id,
                                    required_config_items: [ "MISSING_KEY" ],
                                    files: [ { path: "/workspace/report", content: script } ])

    read = payload(call_tool("get_custom_tool", project_id: @project.id, tool_id: tool.id))
    assert_equal [ { "path" => "/workspace/report", "binary" => false, "size" => script.bytesize, "content" => script } ],
                 read["files"]
    assert_equal [ "MISSING_KEY" ], read["missing_config_items"]
  end

  test "an upload_id is spent only on the path, project and user it was issued for" do
    tool = create_tool
    upload = upload_binary("/workspace/report")

    other_path = call_tool("update_custom_tool", project_id: @project.id, tool_id: tool.id,
                                                 files: [ { path: "/workspace/other", upload_id: upload["upload_id"] } ])
    assert_match(/issued for another path, project or user/, text(other_path))

    altered = call_tool("update_custom_tool", project_id: @project.id, tool_id: tool.id,
                                              files: [ { path: "/workspace/report", upload_id: "#{upload['upload_id']}x" } ])
    assert_match(/invalid or has expired/, text(altered))
    assert_empty tool.reload.tool_files
  end

  test "using an upload before its bytes are PUT says what to do" do
    tool = create_tool
    upload = payload(call_tool("create_tool_file_upload", project_id: @project.id, path: "/workspace/report"))

    body = call_tool("update_custom_tool", project_id: @project.id, tool_id: tool.id,
                                           files: [ { path: "/workspace/report", upload_id: upload["upload_id"] } ])

    assert tool_error?(body)
    assert_match(/PUT the file to its upload_url first/, text(body))
  end

  test "malformed file entries are refused before anything is saved" do
    tool = create_tool(files: [ { path: "/workspace/a", content: "a" } ])

    {
      [ { path: "/workspace/a", content: "x", upload_id: "y" } ] => /not both/,
      [ { path: "/workspace/a" } ] => /pass content \(text\) or upload_id/,
      [ { path: "/workspace/a", content: "x" }, { path: "/workspace/a", content: "y" } ] => /named twice/,
      [ { path: "/workspace/nope", remove: true } ] => /not one of the tool's files/,
      [ { path: "/etc/passwd", content: "x" } ] => %r{must start with /workspace/}
    }.each do |files, message|
      body = call_tool("update_custom_tool", project_id: @project.id, tool_id: tool.id, files: files)
      assert tool_error?(body), files.inspect
      assert_match message, text(body)
    end
    assert_equal [ "a" ], tool.reload.tool_files.map(&:content)

    outside = call_tool("create_tool_file_upload", project_id: @project.id, path: "/tmp/report")
    assert_match(%r{must start with /workspace/}, text(outside))
  end

  test "a viewer can read a tool but cannot upload to it" do
    tool = create_tool
    viewer = create(:user, :viewer, :onboarding_completed, company: @company,
                                                           email: "client-#{SecureRandom.hex(3)}@external.com")
    @project.add_collaborator(viewer)
    token = viewer.regenerate_mcp_token!

    assert_not tool_error?(call_tool("get_custom_tool", project_id: @project.id, tool_id: tool.id, token: token))
    body = call_tool("create_tool_file_upload", project_id: @project.id, path: "/workspace/report", token: token)
    assert tool_error?(body)
    assert_match(/Not allowed/, text(body))
  end

  private

  def create_tool(files: [])
    created = payload(call_tool("create_custom_tool", project_id: @project.id, name: "tool_#{SecureRandom.hex(3)}",
                                                      display_name: "Tool", docker_image: "alpine:3.22", files: files))
    Tool.find(created["id"])
  end

  def upload_binary(path)
    upload = payload(call_tool("create_tool_file_upload", project_id: @project.id, path: path))
    put_bytes(upload["upload_url"], ELF)
    upload
  end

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
