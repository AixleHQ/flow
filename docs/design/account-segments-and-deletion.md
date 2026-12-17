# Account segments and Pending Deletion

Built.

Two additions to the Account Status of a company, asked for together:

- **Active Internal** and **Active Partner**, so that our own accounts and our
  partners' are counted apart from customers. Active Customer on a Paid Account
  that Aixle manages is then the real number of customers.
- **Pending Deletion**: a super admin marks a company, nobody can use it any
  more, and a daily sweep deletes it once its grace period is over. Abandoned
  trials are marked by the same sweep.

The dashboard these statuses show on is [tenant-usage-report.md](tenant-usage-report.md) §7.

## 1. Segment

`companies.account_segment`, a string, `null: false`, default `customer`
(`Company::ACCOUNT_SEGMENTS`):

| Value | Who | Set by |
|---|---|---|
| `customer` | Everyone else, and every company that existed before | default |
| `internal` | Our own accounts: testing, demos, staff | an operator, on the company's admin form |
| `partner` | A partner that implements or resells Aixle | an operator, on the company's admin form |

A segment is set by hand only. Being an agency (agency-partners.md) does not make
a company a partner: an agency's own workspace can be a customer, and a partner
need not run an agency.

The segment changes nothing but the counts. Billing, limits, Slack posts and
PostHog are the same for every segment.

### 1.1 How it composes with the status

`Billing::AccountClassification#account_status` reads the billing status first.
Only a company in good standing reads its segment:

| Billing status | Segment | Account status |
|---|---|---|
| active | customer | Active Customer |
| active | internal | Active Internal |
| active | partner | Active Partner |
| anything else | any | what the billing says: Trial – Active, Trial – Expired, Account Locked – nonpayment, … |

An internal account whose trial ran out reads Trial – Expired, so a problem with
the account is not hidden behind its segment.

An agency's copy of the dashboard and its client list are not told who an account
is to us: they call `account_status(with_segment: false)`, which reads Active
Customer for every segment, and the agency report sends no segment.

### 1.2 The dashboard

- The table and the tiles open filtered by **Segment: Customer**. Clearing the
  filter shows every company. The URL names the segment only when it differs from
  the default; `segment=all` is the cleared filter.
- The Companies tile counts every active company, measured or not. While only the
  segment narrows the page, that count comes from the server, per segment
  (`snapshot.segments`), so a company with no usage yet is still counted. Once any
  other filter is set, it counts the measured companies that match, as before.
- The tile's split counts Active Internal and Active Partner as their own groups
  (internal, partner), never as paying.
- People and Projects still count the whole platform.

## 2. Pending Deletion

A new AASM state of `Company`, `pending_deletion`, entered with the event
`schedule_deletion` from `active`, `suspended` or `archived`, and left with
`activate`. The operator picks Schedule deletion in the company's State event on
the admin form.

### 2.1 What is refused

A company that ever paid is never marked: it stays a Canceled Customer, and its
data is kept. Deleting one by hand with the admin's Destroy is still possible.

`Company#deletion_refusal` gives the reason, and a model validation adds it when
the state is about to become `pending_deletion`. A guard on the AASM event would
not do: the admin's `state_event` fires an event only when `may_fire?`, so a
refused guard would save nothing and say nothing.

| Refused when | Message |
|---|---|
| `first_paid_at` is set | the company paid, so it is kept and never deleted |
| a Stripe subscription still bills it, or an AWS Marketplace licence is `active` or `ending` | cancel the subscription first |

### 2.2 `first_paid_at`

Stamped by `Company` itself, on the first save where the company is billable
(`billing_state` active) and has a payer: a Stripe subscription, or AWS Marketplace
as `billing_provider`. It is stamped there rather than in the webhooks so every
path that starts a subscription stamps it. It is never cleared.

The migration that adds it fills it in for the companies that already paid:

- the earliest `subscribed_at` of a Marketplace licence bound to the company;
- a company that subscribed through Stripe — it has a `stripe_subscription_id`,
  is blocked as `canceled` or `payment_failed`, or has a billing cancellation —
  gets the earliest time its billing log shows it `active`, or its creation if
  the log has none.

Stripe is not asked. A `stripe_subscription_id` is cleared only by the switch to
AWS Marketplace, which leaves a licence behind, so the database already holds the
answer for every company that paid either way.

### 2.3 While pending

- **Six months of grace.** `deletion_due_at` is set to six months from marking
  (`Company::DELETION_GRACE`) and shown on the company's admin page.
- **Nobody gets in.** `CompanyMembership.usable` is an active membership of a
  company not pending deletion. `User#active_memberships`, sign-in, magic links,
  OAuth, OIDC, MCP authorization, the client API and API v1 read it instead of
  `active`. The membership rows themselves are untouched, so restoring the
  company gives every member their access back.
- **Nothing runs.** `SessionService` already refuses to start a session in a
  company that is not `active`.
- **The member is told.** A person whose only workspace is pending deletion
  lands on the sign-in page's workspace screen, headed "Workspace pending
  deletion", which names the workspace and says: "is pending deletion. Please
  contact support at <address> if this is a mistake." A person already signed in is signed out on their next request to the
  company and sent to the same screen. The address is `Settings.support_email`
  (`SUPPORT_EMAIL`).
- **The owners are emailed once**, when the company is marked, whatever its
  segment: when it is deleted, that nobody can sign in, and whom to write to
  (`CompanyDeletionMailer#scheduled`). No reminder follows.
- **The email domain stays claimed** until the company is deleted, so nobody else
  can take it while the company may still come back.

### 2.4 Restoring

`activate` returns the company to `active`, clears `deletion_due_at` and stamps
`deletion_restored_at`. The admin's notice after marking says so.

### 2.5 The sweep

`company_deletion_sweep_workflow`, daily at 05:15 UTC, overlap skipped. Two
activities, in this order:

1. `tenants_mark_abandoned_trials_activity` — `Companies::AbandonedTrials` (§3).
2. `tenants_purge_pending_deletion_activity` — `Companies::Purge` destroys every
   company pending deletion whose `deletion_due_at` has passed, the way the admin's
   Destroy does. One it cannot destroy today stays pending and is tried again the
   next day: it started paying after all (`deletion_refusal`), or a session's
   runtime is still being torn down. The activity logs counts; a failure goes to
   the error tracker with the company's id.

## 3. Abandoned trials

Where we host, a customer that stopped and never paid is marked for deletion
after 90 days:

- the account status is Trial – Expired (`allowance`) or Pending activation
  (`awaiting_subscription`), and the company is `active`;
- the segment is `customer`, and `first_paid_at` is empty;
- it stopped 90 days ago or earlier: the last entry of its billing-state log, or,
  for a company older than the log, the end of its trial;
- a company restored from Pending Deletion gets 90 days again, counted from
  `deletion_restored_at`.

Marking needs no setting: the first sweep after a deploy marks every company
that already qualifies, and its owners get the email at once. The activity logs
the ids of the companies it marked.

## 4. Left out

- **A reseller's clients.** Whether the clients of a partner that resells count as
  customers is still open; today they are customers unless an operator sets their
  segment.
- **How long a canceled customer is kept.** Kept for good today; a retention
  period is for legal to assess.
- **What deleting leaves outside the database.** The sweep deletes what the
  admin's Destroy deletes. A Stripe customer made at card entry stays in Stripe.
- **Public pages.** A page anyone with its link (or its password) can open is
  still served while its company is pending deletion; one shared with the company
  is closed with the company's memberships.
