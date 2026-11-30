# frozen_string_literal: true

require "mcp"

module Tools
  # The personal (session-less) MCP server: authenticated by a user's
  # amcp_ token or an OAuth access token an app holds for them, serves every registry tool with `audience :user` — the
  # user-level surface over Aixle (companies, projects, boards, workflows,
  # ...). No shadow rows, no session: handlers run straight from the registry
  # with (params, user), and every data access inside them goes through the
  # same policies as the UI.
  class PersonalMCPRequestHandler
    def initialize(user, credential: PersonalMCP::Credential.token(user))
      @user = user
      @credential = credential
    end

    # Returns a Rack response triple.
    #
    # No protocol-version shim: the gem owns negotiation for both eras of the
    # SEP-2575 dual-era model, and since mcp 1.2.0 it owns them correctly.
    # `initialize` negotiates legacy versions only — an offer of 2026-07-28
    # (Claude Code always offers it) is answered with a counter-offer of the
    # newest handshake version rather than echoed — and a modern client, which
    # runs `server/discover` plus a per-request `_meta` envelope instead of a
    # handshake, gets the `resultType` (SEP-2322) and `ttlMs`/`cacheScope`
    # (SEP-2549) stamps that era makes REQUIRED on list results. 1.1.0 did
    # neither: it echoed 2026-07-28 back through `initialize` and stamped
    # nothing on either wire, so every list response failed the client's
    # schema check and no tools were ever registered. Leaving the
    # `configuration` unpinned is deliberate — a pin only scopes the handshake
    # counter-offer, and the gem's own default there is already the newest
    # version its result bodies conform to.
    #
    # `dns_rebinding_protection: false`: the SDK's own default only accepts a
    # loopback `Host`, which 403s every request to a deployed host. The
    # protection it provides is aimed at localhost servers a browser can reach
    # with implicit trust — this endpoint authenticates from a bearer token in
    # a header, never a cookie, so a rebound browser request arrives without a
    # credential and is answered with 401.
    #
    # `serve_subscriptions_listen: false`: a server built for one request cannot hold a
    # `subscriptions/listen` stream open, so the SDK's default answered the method with
    # an SSE stream that ended at once, and advertised `listChanged` in
    # `server/discover` as if it could. A modern client whose transport treats that
    # ended stream as a failed connection drops the whole server: Copilot CLI 1.0.108
    # ("sse response ended before an event ID was received; cannot resume") listed no
    # tools at all. Refused, the method is unimplemented and nothing advertises it.
    def call(request)
      transport = MCP::Server::Transports::StreamableHTTPTransport.new(
        server, stateless: true, dns_rebinding_protection: false, serve_subscriptions_listen: false
      )
      transport.handle_request(request)
    end

    private

    attr_reader :user, :credential

    def server
      # The user's own selection, not the whole registry: a client that is only
      # ever asked about boards should not carry 80 tool schemas in its context.
      definitions = PersonalMCP.definitions_for(user)

      mcp = MCP::Server.new(
        name: PersonalMCP::NAME,
        instructions: PersonalMCPGuides::INSTRUCTIONS,
        tools: definitions.filter_map { |defn| publishable(defn) },
        prompts: PROMPTS.map { |spec| define_prompt(spec, definitions) },
        resources: [ *PersonalMCPGuides::SKILLS.map { |skill| skill_resource(skill) }, reference_resource ],
        server_context: { user: user }
      )
      serve_skills_extension(mcp)
      mcp
    end

    # A definition the gem refuses would otherwise raise out of tools/list and
    # 500 every request this user's client makes, rather than costing them the
    # one tool. See Tools::MCPRequestHandler#publishable.
    def publishable(defn)
      define_tool(defn)
    rescue StandardError => e
      Rails.logger.error("[PersonalMCP] #{defn.name} could not be published: #{e.class}: #{e.message}")
      nil
    end

    def define_tool(defn)
      current_user = user
      current_credential = credential

      MCP::Tool.define(
        name: defn.name,
        description: defn.description,
        input_schema: defn.input_schema,
        annotations: mcp_annotations(defn),
        meta: defn.tags.any? ? { "ai.aixle/tags" => defn.tags.map(&:to_s) } : nil
      ) do |server_context:, **arguments|
        handler = defn.handler_class.new(params: arguments.deep_stringify_keys, user: current_user,
                                         credential: current_credential)
        result = handler.execute
        MCP::Tool::Response.new(
          CallExecutor.response_content(result),
          error: (result[:exit_code] || result["exit_code"]) != 0
        )
      rescue PersonalTools::Base::UnauthorizedError, PersonalTools::Base::NotFoundError,
             Versions::StaleVersion, Versions::InUse => e
        MCP::Tool::Response.new([ { type: "text", text: e.message } ], error: true)
      rescue StandardError => e
        Rails.logger.error("[PersonalMCP] #{defn.name} failed: #{e.message}")
        MCP::Tool::Response.new([ { type: "text", text: "Tool execution failed: #{e.message}" } ], error: true)
      end
    end

    def mcp_annotations(defn)
      return nil if defn.annotations.blank?

      a = defn.annotations
      {
        read_only_hint: a.fetch("readOnlyHint", false),
        destructive_hint: a.fetch("destructiveHint", true),
        idempotent_hint: a.fetch("idempotentHint", false),
        open_world_hint: a.fetch("openWorldHint", true)
      }
    end

    # Commands a person runs (`/flow:setup_project` in Claude Code): the model
    # cannot call a prompt, so the guides reach it as skills instead. `render`
    # takes the tools this server is serving (the catalog describes exactly
    # those, no more) and is called inside the block, so nothing is rendered
    # until a client actually asks for that prompt.
    PROMPTS = [
      { name: "setup_project", render: ->(_defs) { PersonalMCPGuides.setup_project },
        title: "Aixle project setup guide",
        description: "How to take an Aixle project from nothing to a running workflow: company and " \
                     "project, integrations, repositories, secrets, tools/skills/MCP servers, agents, " \
                     "the board, then the workflow and its trigger." },
      { name: "build_workflow", render: ->(_defs) { PersonalMCPGuides.build_workflow },
        title: "Aixle workflow building guide",
        description: "How to build an Aixle workflow end-to-end: concepts, the order to call the " \
                     "workflow tools, step/sub-step structure, running and inspecting runs." },
      { name: "author_step", render: ->(_defs) { PersonalMCPGuides.author_step },
        title: "Aixle step authoring guide",
        description: "How to write a good Aixle workflow step: instructions, agent/tools/skills, " \
                     "sub-steps, dependencies, and failure handling." },
      { name: "publish_template", render: ->(_defs) { PersonalMCPGuides.publish_template },
        title: "Aixle template publishing guide",
        description: "How to turn a working project or workflow into a template for the public catalog: " \
                     "export it, make it portable with inputs, and open the pull request." },
      { name: "tool_catalog", render: ->(defs) { PersonalMCPGuides.tool_catalog(defs) },
        title: "Aixle tool catalog",
        description: "Every tool this server exposes, grouped by area (account, integrations, project " \
                     "resources, board, workflows) with a one-line summary each." }
    ].freeze

    def define_prompt(spec, definitions)
      MCP::Prompt.define(name: spec[:name], description: spec[:description]) do |_args, server_context: nil|
        MCP::Prompt::Result.new(
          description: spec[:title],
          messages: [ MCP::Prompt::Message.new(
            role: "user", content: { type: "text", text: spec[:render].call(definitions) }
          ) ]
        )
      end
    end

    # The guides for the model (SEP-2640). A client without the Skills
    # extension reads each `SKILL.md` as an ordinary resource, so the resource
    # is what serves the file in both cases.
    def skill_resource(skill)
      uri = PersonalMCPGuides.skill_uri(skill[:name])

      MCP::Resource.define(uri: uri, name: skill[:name], description: skill[:description],
                           mime_type: "text/markdown") do
        MCP::Resource::TextContents.new(uri: uri, mime_type: "text/markdown",
                                        text: PersonalMCPGuides.skill_markdown(skill))
      end
    end

    # Handlers rather than the gem's `skills:` registry: a registered skill
    # carries the digest of its file, so the registry would render every guide
    # on every request this server is built for, `tools/call` included. Here a
    # guide is rendered only for `skills/list` and `skills/get`.
    def serve_skills_extension(mcp)
      mcp.skills_handlers(
        list: ->(_params) { PersonalMCPGuides::SKILLS.map { |skill| skill_manifest(skill) } },
        get: lambda do |params|
          skill = PersonalMCPGuides::SKILLS.find { |s| PersonalMCPGuides.skill_uri(s[:name]) == params[:uri] }
          skill && skill_manifest(skill)
        end
      )
    end

    def skill_manifest(skill)
      uri = PersonalMCPGuides.skill_uri(skill[:name])

      MCP::Skill.new(
        uri: uri,
        frontmatter: { name: skill[:name], description: skill[:description] },
        resources: [ MCP::Skill::ResourceEntry.from_content(uri: uri, content: PersonalMCPGuides.skill_markdown(skill)) ]
      )
    end

    # The full domain model, served as a resource rather than inlined into a
    # guide: it is ~500 lines and only some callers ever need it.
    def reference_resource
      MCP::Resource.define(
        uri: PersonalMCPGuides::REFERENCE_URI,
        name: "aixle-system-reference",
        description: "The Aixle platform reference: entities and their relationships, scoping, " \
                     "triggers and automation, agent runtimes and the container a step executes in.",
        mime_type: "text/markdown"
      ) do
        MCP::Resource::TextContents.new(
          uri: PersonalMCPGuides::REFERENCE_URI,
          mime_type: "text/markdown",
          text: PersonalMCPGuides.system_reference
        )
      end
    end
  end
end
