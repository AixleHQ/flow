# Calls to providers: retries, waits and deadlines

Built. How Flow calls code hosts and trackers (GitHub, GitLab, Azure DevOps,
Bitbucket, Jira, Linear, YouTrack) and how long one call, and one request, may take.
The problem is described in sections 5.8 and 8.2 of the technical debt and
architecture review of 2026-12-10.

## One retry policy: `Http::VendorClient`

The REST and GraphQL clients (`jira/client.rb`, `azure_devops/client.rb`,
`bitbucket/client.rb`, `gitlab/rest.rb`, `youtrack/client.rb`, `linear/client.rb`,
`github/projects_api.rb`) inherit `Http::VendorClient`
(`app/services/http/vendor_client.rb`). It owns:

- **What is retried.** Only a read. A throttled read (429) is retried after the
  provider's `Retry-After`, kept between 0.5 and 30 seconds; Jira only up to 10
  seconds, and Linear, GitHub and YouTrack do not wait out a rate limit at all. A
  read that met a server error is retried with a growing delay (YouTrack only for a 502,
  503 or 504). Two retries at most.
- **A write whose outcome is unknown.** A write that timed out or met a server error
  may have landed, so it raises the client's `OutcomeUnknown`; the caller recovers
  with a read, never by sending it again.
- **One 401** is retried once after the client gets a fresh credential, where it can.
- **One log line per call**, with the provider's request id and never a header or a body.

A client sends the call and turns a final answer into its own error class; the error
codes callers branch on are the client's own. The gitlab gem (repositories) and
Octokit (repositories, checks, tokens) are not on this class; the deadline below
still applies to them.

## Waiting between retries: `Http::RetryWait`

A web request (`Web` and `Api::V1`, through `ProviderCallBudget`) may spend 5 seconds
in all sleeping between retries. A wait it cannot afford ends the call with the error
it already had. The gitlab gem makes one attempt on a 429 inside a web request.

## The deadline of a request: `Http::Deadline`

A request has a time limit for all its provider calls together
(`Settings.provider_calls`): 30 seconds for a page, 90 seconds for an agent's tool
call, and 90 seconds for connecting, editing or testing a connection, the OAuth
callbacks of Jira, GitLab, Linear and Azure DevOps, GitHub's App setup redirect, and
inspecting an Azure DevOps
organization (`connect_deadline` on those actions), whose chains of calls a slow but
working provider would otherwise fail every time. Azure's connect chain can be run
again after it stops partway: the projects are approved only at its end. Each call gets the lesser of its own timeout and the time left; with no time
left it is not sent and fails as a timeout, a write included, since it never left. A
write is not started with less than 10 seconds left (`WRITE_FLOOR`, or its own timeout
when that is shorter): cut shorter, a write that lands would time out as an unknown
outcome, and the caller could send it again. A GraphQL query goes out as a POST but is a
read: Linear's and GitHub Projects' clients mark it (`request.options.context[:read]`) and it
gets no floor.

The limit is on the time a call may wait for an answer, not a hard stop: Net::HTTP
spends the connect and the read timeout one after the other, so a last call can end
up to one connect timeout (5 seconds by default) past the deadline.

An OAuth token request (Jira, GitLab and Linear refreshes and code exchanges, the Azure
administrator's sign-in) is never cut: a refresh rotates the refresh token and a code
is spent on first use, so one that times out after the provider acted loses the
credential, GitHub's single-use code of the App setup redirect included. It keeps its own timeout while any time is left, so it can run past the
deadline by up to that timeout (`Http::Deadline::Middleware, whole: true`, which cuts
the same connection's reads as usual).

Octokit retries a timed-out PUT or DELETE. If the deadline runs out before the retry,
the write was sent once and may have landed, so it fails as a plain timeout, which the
clients report as an unknown outcome, not as a call that was never sent.

`Http::RetryWait` never sleeps past the deadline.

It is applied by `Http::Deadline::Middleware` in every Faraday connection of these
clients and of the Azure connect flow (`TenantDiscovery`, `OwnershipProof`, token
acquisition), in Octokit's middleware (`config/initializers/octokit.rb`, which also
gives Octokit an explicit 5 seconds to connect and 60 to read), by an HTTParty connection adapter
in the gitlab gem, and directly in YouTrack's and the MCP registry's `Net::HTTP`. A
deadline cuts timeouts, not sleeps, so under any deadline the gitlab gem makes one try
on a 429 instead of sleeping out GitLab's `Retry-After`.

Removing a connection deletes its webhooks at the provider and, for a GitLab service
account, revokes its token. Flow keeps nothing to try that again with, so this cleanup is
not held to the request's limit: each step gets 10 minutes of its own
(`Http::Deadline.for_cleanup`).

Jobs and Temporal activities have no deadline and no waiting budget: they wait as
long as the provider asks.

## Agent tools (MCP)

Decided: an agent's tool call gets the 90-second deadline and no waiting budget.

- The MCP server runs on its own Puma (`config/puma_mcp.rb`), so a slow tool does not
  take a thread from people's pages, and an agent would rather a throttled read
  succeed after a wait than fail fast. So a tool waits as long as the provider asks.
- The agents' MCP clients give up on a tool call after about two minutes. A tool
  that runs past that has its answer thrown away, and the agent may send a write
  again that has already landed. The deadline ends the provider calls before then.

## Not covered

- Teams' bot and Graph clients sleep up to 5 seconds once before their one retry,
  and are reached from the Teams webhook, which has no deadline.
- Azure's pull request completion re-reads the pull request with a sleep between
  reads (`AzureDevops::PullRequestService#confirm_completion`); it runs in agent tools,
  where the deadline bounds the reads but not the sleep.
- File transfers (`Trackers::FileTransfer`) keep their own timeouts.
- The gitlab gem's adapter is not told the request's method (HTTParty passes it
  options without one), which is why the write floor applies to its reads too.
