# Azure DevOps pull requests on the pull-request port

**Status:** Built in two steps (§4). Step 1, 2026-11-30 (#923): the port covers Azure and the replaced Azure
tools are deprecated. Step 2 (#925): the deprecated tools are removed and their attachments moved to the replacements.

## 1. Why

Azure DevOps was the first code host with pull-request tools and kept its own: 14
`azure_devops_*` tools for pull requests, threads, reviewers, votes, policies and
completion. When the provider-neutral `pull_request_*` tools came with Bitbucket
([bitbucket-integration.md](./bitbucket-integration.md) §4.2), Azure stayed out, so a
workflow, a skill or a catalog template written for GitHub, GitLab or Bitbucket did not run
on an Azure repository, and agents had two vocabularies for one job.

## 2. What changed

`PullRequests::AzureDevops::Provider` implements the port over the existing
`AzureDevops::PullRequestService`, and `PullRequests::PROVIDERS` lists `azure_devops`. The
`pull_request_*` tools, their ledger, merge guard and `pull_requests` capability now cover
Azure repositories as they cover the other hosts.

| Removed Azure tool | Replaced by | What differs |
|---|---|---|
| `azure_devops_list_pull_requests` | `pull_request_list` | states map to open, merged, closed |
| `azure_devops_get_pull_request` | `pull_request_get` | linked work items are not in the port's value |
| `azure_devops_get_pull_request_changes` | `pull_request_changes` | latest iteration only; no line counts |
| `azure_devops_create_pull_request` | `pull_request_create` | — |
| `azure_devops_update_pull_request` | `pull_request_update` | adds a new target branch and close (abandon) or reopen |
| `azure_devops_list_pull_request_threads` | `pull_request_list_comments` | threads flattened; a comment id is `<thread>/<comment>`; system comments left out |
| `azure_devops_create_pull_request_thread` | `pull_request_add_comment` | latest iteration only |
| `azure_devops_reply_pull_request_thread` | `pull_request_add_comment` with `reply_to` | `reply_to` is a comment id; its thread is the part before the slash |
| `azure_devops_complete_pull_request` | `pull_request_merge` | no strategy means Azure's (merge commit unless a policy limits it), not squash; `fast_forward` is a rebase |
| `azure_devops_vote_pull_request` | `pull_request_review` | votes as the connection itself: approve 10, unapprove 0, request_changes −5; 5 and −10 are not offered |

Seven stay Azure-only, because the port has no word for them:
`azure_devops_add_pull_request_reviewer`, `azure_devops_list_pull_request_reviewers`,
`azure_devops_update_pull_request_thread`, `azure_devops_link_work_item`,
`azure_devops_get_pull_request_policies` (`pull_request_checks` gives only the verdict of
the blocking policies), `azure_devops_list_builds` and `azure_devops_list_connections`.

## 3. Decisions

1. **Two steps, expand then contract.** A read-only check of production on 2026-11-30 found
   the old names in step instructions, so removing the tools in the same release would have
   made that release depend on a hand edit of customer instructions. Step 1 adds and
   deprecates (each description starts "Deprecated: use pull_request_…"); step 2 removes.
2. **Step 1 leaves attachments alone.** A workflow keeps the Azure tools it has; the
   `pull_request_*` tools reach it only when someone attaches them. Attaching them beside
   the old ones would have put write tools in steps whose instructions forbid writing to a
   pull request by naming the `azure_devops_*` prefix. Step 2's migration
   `ReplaceAzurePullRequestTools` replaces each deprecated link with its replacement, in every
   workflow, step and unfinished session, after the instructions are edited. It runs before the
   reconciler retires the old rows and matches them retired or not.
3. **`checks` reads branch policies.** A green build is not merge eligibility on Azure, so
   the verdict follows the blocking policies, and the items name every enabled one.
4. **A review needs the connection's identity.** Azure records a vote only for the identity
   that casts it, so the adapter reads it from Connection Data (`_apis/connectionData`, a
   preview api-version) before voting.
5. **No acting as a person.** Flow holds no personal Azure tokens, so `user_id` on the
   pull-request tools is refused for Azure, as for any host without a user identity.
6. **The Azure operation ledger is left as history.** Its four writes now go through
   `PullRequestOperation`; `AzureDevopsOperation` keeps its rows and has no new writer.
7. **An Azure DevOps connection is not attachable.** With the pull requests on the port, only
   `azure_devops_list_builds` and `azure_devops_list_connections` take a connection, and they
   take the connection of a repository attached to the session, which is in the session's
   set already ([session-integrations.md](./session-integrations.md) §3). `azure_devops` leaves
   `Integration::ATTACHABLE_PROVIDERS`, the backfill and the new-session defaults, so no picker
   offers it and a new attachment is refused. Links made before stayed through step 1;
   step 2's migration `DetachAzureDevopsIntegrations` removes them. Builds of a connection with no repository
   in the session, such as a pipeline building a GitHub repository, are out of reach.

## 4. Release

Step 1 needed nothing by hand and changed no existing workflow: the deprecated tools stayed
attached and served, and the agent of an Azure pull request trigger was still pointed at them.

Step 2 ships in a later release than step 1. Before its deploy, step instructions and skills
that still name a deprecated tool are edited to name its replacement, and an instruction that
forbids pull request writes by the `azure_devops_*` prefix also names `pull_request_*`: the
migration gives such a step the replacements of the write tools it had. After the deploy
nothing is left to run: the migrations move the tool attachments and remove the Azure DevOps
integration links, and the pull request trigger's note names the `pull_request_*` tools on
Azure too.
