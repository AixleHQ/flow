# Product analytics

How Aixle Flow reports usage to PostHog (tasks #224 and #436), and the rules a change
to it has to keep. PostHog is for behaviour; Sentry stays for errors.

## When anything is sent

Only from the hosted product (`Deployment.saas?`) with `POSTHOG_KEY` set, never while a
super admin impersonates someone, and only for a company it is on for.
There is no consent banner and no opt-in: the Privacy Policy and the Terms of Use tell
people about analytics, and Do Not Track and Global Privacy Control do not switch it off.
`Analytics.enabled?` and `Analytics.browser_config` decide; every page gets an
`analytics` prop, and the browser loads posthog-js only when it says `enabled: true`. Development sends nothing unless
`POSTHOG_ENABLE_IN_DEV=1`. The test settings are self-hosted with no key, so the suite
sends nothing unless a test calls `enable_analytics!`.

Pages whose URL is a credential — `/login/magic/:token`, `/password/reset/:token`,
`/invitations/:token`, `/agency_invitations/:token`, `/agency_proposals/:token`,
`/share/:token` — get `capture: false`: analytics is not loaded. `before_send` scrubs the same paths, and the `token`,
`code`, `state` and `email` query parameters, as a second line of defence
(`shared/lib/urlScrub.ts`). Admin pages are Administrate, with no Inertia and no
analytics.

Not built yet: the region gate (no analytics for the EU, the EEA, the UK and
Switzerland, #224 §1.1). It waits on which header our edge sets for the country, and
`POSTHOG_KEY` is not set in production before it ships.

## Who it is on for

`Analytics.enabled_for?(company)` is the one place that decides, for server events,
the browser's `analytics.enabled` and Sentry Replay alike. Today it reads
`companies.analytics_enabled`: on by default, and a super admin turns it off on the
company's page in the admin console. Each change is an `Audit` row
(`analytics_enabled_change`) naming who made it. No company yet (a signup in progress)
counts as on. Where the answer comes from may change (a feature flag, the country of
the request); nothing outside that method reads the column.

| `analytics_enabled` | PostHog events | PostHog recordings | Sentry Replay |
|---|---|---|---|
| true (default) | sent | after the current Terms of Use are accepted | 10% sample and on error |
| false | not sent; posthog-js is not loaded | never | never |

The browser follows the company the person has open; a server event follows the
company it belongs to, including events charged to `Company#analytics_owner` or to a
trigger's author. The flag is read on every request, so a change applies by the next
page load. Sentry error tracking stays on either way. A call to the personal MCP
server belongs to no company, so it is reported only while analytics is on for every
company the person belongs to.

## Session recording gate

The server shares `record: true` only when the signed-in person has accepted the
current Terms of Use version and analytics is on for the open company
(`Analytics.recording_allowed?`). The client starts the recorder by hand
(`disable_session_recording: true`) and never on the pages shown before that
acceptance: `Auth/*`, `Workspaces/NewPage`, `Invitations/*`, the agency invitation
and proposal pages, and `Legal/*` (`recordablePage` in `shared/lib/analytics.ts`).
Events and pageviews are still sent there.

## Identity

`distinct_id` is the user id. No email, no name, no IP (`$geoip_disable` on server
events; "Discard client IP data" in the project). Company facts ride on every event
(`Analytics::Context`), because one person can belong to several companies and group
analytics is a paid add-on.

A stranger's signup crosses browsers: the form sends the anonymous `distinct_id`, it
travels in the encrypted `WorkspaceSignupTicket`, and
`#confirm` aliases the anonymous id to the new user.

Events no person caused go to `Company#analytics_owner` — `companies.created_by`, or
the oldest active admin once that person has left. Runs started by a trigger go to the
person who started them, else the trigger's author, else nowhere.

## Where events come from

| Source | Mechanism |
|---|---|
| Server, explicit | `Analytics.capture(event, user:, company:, …)` — signup, onboarding, billing, Stripe webhooks, the trial |
| Server, models | `AnalyticsTracked` / `AnalyticsResource` callbacks, charged to `Current.analytics_actor` — set by the web controllers (`via=ui`) and the Flow MCP server (`via=mcp`); a change with no actor reports nothing |
| Server, runs | `Analytics::RunReport`, from `WorkflowRun` callbacks |
| Server, MCP calls | `Analytics::MCPCalls` wraps the personal MCP server in PostHog's MCP analytics (`PostHog::MCP` from `posthog-ruby`): one `$mcp_*` event per call, handshake and listing. Its payload capture is off, and so are the `context`, `llm_model` and `conversation_id` arguments it would add to every tool's schema. The session-scoped server agents use reports nothing |
| Client | `analytics.track` in `shared/lib/analytics.ts`, plus `$pageview` on Inertia's `navigate` and the router's `error` / `httpException` events |

Server events leave through `Analytics::CaptureJob` → `Analytics::Client` (PostHog's
batch API), retried a few times and then dropped: a PostHog outage never fails a
request. MCP events take the same path: `posthog-ruby` supplies only the MCP
instrumentation, never its client, whose in-process queue is lost on restart and
duplicates Solid Queue.

## Session replay

Everything is masked (`maskTextSelector: '*'`) except elements inside
`data-ph-unmask` — static navigation only, never anything that renders customer
data. `data-ph-block` removes an element from recordings entirely: agent terminals
and IDE frames, session logs and artifacts, config values, the MCP token shown once,
code and diff viewers. Recordings carry no console output and no network requests
(`enable_recording_console_log: false`, `capture_performance: false`,
`recordHeaders`/`recordBody: false`). Autocapture keeps no text and no attributes; a button is
named with `phName()` (`data-ph-capture-attribute-ph_name`). The recorder is bundled
(`posthog-js/dist/module.full.no-external`), so no PostHog script host is contacted.
The client reads the project's remote config (`/array/<key>/config` on PostHog's
asset host) and nothing else from PostHog: `/flags`, surveys, product tours and
conversations are off. That read has to happen: posthog-js records only once the
remote config says replay is on for the project (**Record user sessions** in the
project's replay settings), whatever `startSessionRecording` asks. With it turned off
(`advanced_disable_flags`, as first shipped) no session was ever recorded. What the
remote config could widen is pinned in `shared/lib/analytics.ts`, where an explicit
client value wins: console logs, network headers, bodies and timing, canvas
(`captureCanvas.recordCanvas: false`), heatmaps (on) and exception capture (off:
Sentry has the browser's errors). The project's sampling, minimum duration and
triggers do apply, on top of `record`.

A recording of the project pages, as PostHog plays it back: navigation labels only,
every name and text masked.

![Session replay with all text masked except navigation](../design/images/product-analytics/01-replay-masking.png)

## Heatmaps

`capture_heatmaps: true` sends the coordinates of clicks, rage clicks, dead clicks and
mouse moves, with no text and no element. A `$$heatmap` event carries every page's
points since its last flush, keyed by the page's full address. `before_send` scrubs
those addresses like every other URL and drops the points of a credential page, which
client-side navigation can leave in the buffer for the next page to send. They run
wherever events are sent, the pages that are never recorded included.

PostHog shows a heatmap over a recording of the page (**View heatmap** in the
player), so the site is never framed by PostHog (`frame-ancestors 'self'`) and the
toolbar, an external script, is never loaded.

## Event catalog

Every event carries `company_id`, `billing_status`, `managed`, `internal_company`,
`user_role`, `onboarding_state`, `app_version`, `via`, and `project_id` inside a
project; client events add `page_component` and `feature_area` (the spec's areas, plus
`projects` for the project list and a project's overview). A `$pageview` also carries `prev_page_component`: PostHog reports the time
spent on, and the scroll depth of, the page just left on that event (`$prev_pageview_duration`,
`$prev_pageview_max_scroll_percentage`), so page ranking groups by it.

| Event | Side | Properties |
|---|---|---|
| `signup_page_viewed` | client | `source` |
| `signup_email_sent` | server (anonymous id) | — |
| `workspace_created` | server | `auth_method`, `minutes_since_email` |
| `onboarding_step_completed` | server | `step`, `entry`, `position`, `language` |
| `onboarding_agent_connected` / `onboarding_agent_skipped` | server | `provider`, `entry` |
| `onboarding_completed` | server | `entry`, `duration_sec` |
| `project_created` | server | `is_first`, `from_template` |
| `template_installed` | server | `template_slug`, `is_first` |
| `workflow_created` / `workflow_edited` | server | `is_first`, `steps_count`, `created_via` / `change` |
| `workflow_run_started` / `workflow_run_finished` / `workflow_run_failed` | server | `trigger`, `status`, `duration_sec`, `is_first`, `failed_step_index`, `reason` |
| `trial_banner_viewed` | client | `allowance_remaining`, `allowance_unit`, `state` |
| `trial_allowance_exhausted` | server | `allowance_used`, `allowance_unit` |
| `billing_page_viewed` / `checkout_returned` | client | `entry` / `result` |
| `checkout_started`, `subscription_activated`, `payment_failed`, `subscription_cancel_requested`, `subscription_cancel_reverted` | server | `plan`, `days_since_signup`, `actor_user_id` (who opened Checkout, when known), `reason` |
| `invite_sent` / `invite_accepted` | server | `role` |
| `board_task_created` / `_moved` / `_archived` | server | `bulk_count` |
| `step_run_approved` / `_retried` / `_skipped` | server | — |
| `integration_connected`, `resource_created`, `skill_installed`, `connector_installed` | server | `provider` / `type` / `slug` |
| `builder_session_started`, `session_opened`, `docs_opened`, `search_used`, `filter_applied`, `empty_state_viewed` | client | `agent_runtime`, `session_state`, `doc_slug`, `filter` |
| `form_validation_failed`, `request_failed`, `permission_denied_shown` | client | `form`, `fields`, `status` |
| `$mcp_tool_call`, `$mcp_initialize`, `$mcp_tools_list`, `$mcp_resources_read`, `$mcp_prompts_get` | server (MCP) | `$mcp_tool_name`, `$mcp_duration_ms`, `$mcp_is_error`, `$mcp_error_type`, `$mcp_client_name`, `$mcp_client_version`, `$mcp_server_name`, `$session_id`; of the common properties only `via`, `app_version` and `internal_company` |

No property holds text a person typed: ids, enums and counts only.
