# Admin dashboard and tenant usage — technical design

**Status:** Implemented.
**Date:** 2026-10-19
**Code baseline:** `3f13b930`
**Audience:** Engineers changing the admin dashboard, the rollup behind it or the billing rules it reports on; platform operators who read it.
**Related:** [session-admission-queue/](./session-admission-queue/) (what a worker is, admission and release), [operations/stripe-setup.md](../operations/stripe-setup.md) (the meter that bills worker-minutes).

## 1. Request and decisions

Leadership asked for a report of usage across tenants, **to track adoption and to track billing**. The mock-up they shared is a table with one row per tenant for a day, week, month or custom range. Its columns are worker hours, min and max workers, utilization, average and maximum queue wait, and successful and failed sessions, each with the change from the previous period.

Decisions taken on 2026-10-19:

1. **The report is the mock-up**, as the admin's home page: one table, the same periods, the same comparison with the previous period. Two columns are added to it: the billing status of each tenant, and its peak workers. Above it, tiles give the platform at a glance (§7).
2. **Usage is measured for every company**, including companies with no worker limit and companies flagged `managed_by_aixle`. What reaches a provider is unchanged: Stripe in `saas`, AWS Marketplace metering in `aws_marketplace`, nothing in `self_hosted`. The report says for each tenant whether its usage is billed and, if not, why. Free usage made visible is what lets us move a demo tenant onto a paid plan.
3. **Measure by the hour; days, weeks and months are sums.** No daily table.
4. **The dashboard lives in the superadmin area**, as the home page of `/admin`, and the whole admin takes on the Aixle Flow theme (§7).
5. **Free means managed.** Where we host, a company runs without paying only when it is flagged `managed_by_aixle`. Every other company is paying, on a trial, or blocked; there is no other way to run free or unlimited (§8).
6. **One pull request.** Not in it: tracking active people (adoption beyond sessions), recording who changed a worker limit, a CSV export, an agent breakdown. §10 lists them.

## 2. What existed before

| Need | What we had | Gap |
| --- | --- | --- |
| Billed capacity per company | `company_capacity_usages`, written hourly by `Billing::CapacityMeter`: the limit integrated over the hour (`CapacityWindow`, time-weighted). | A company with no limit offers 0 and is dropped (`capacity_window.rb:61`), so it gets **no row at all**. The 2026-10-09 backfill made Dualboot Partners, Acme and Microsoft-Dualboot managed and left their limits unset, so unless a limit has been set on them since, they have no usage rows. |
| Workers actually busy | Nothing aggregated. `session_admissions.admitted_at → released_at` holds every slot held, since #325 (2026-09-25). | Needs a rollup. |
| Queue wait | `session_admissions.created_at → admitted_at`. | Needs a rollup. |
| Session outcomes | `terminal_sessions.state` and `finished_at`, set for `finished`, `failed` and `cancelled` alike. | None. |
| Limit history | `company_capacity_changes`: `company_id`, `max_sessions` (null means cleared), `occurred_at`. | No actor and no source (§10). |
| Superadmin UI | Administrate 1.0 (ERB) under `namespace :admin`, rooted at `users#index`. | No overview page. The theme and React live in the Inertia app. |

## 3. Definitions

- **Worker.** One admitted session in a **project** pool. Agent logins queue in `user:<id>` pools and draw on no company budget (`SessionAdmissionService::AUTH_POOL_LIMIT`), so they are not workers. This is exactly what the company limit governs.
- **Limit.** The company's configured `SessionConcurrencyLimit`, read the way the meter reads it: the change log where the company has an entry, its live row where it has none. **Unlimited** means no limit.
- **Worker hours** (offered). The billing ledger's quantity for the hour: the limit integrated over time, clamped by billing ceilings. It is 0 when the company is unlimited, blocked or inactive. This is what a paying tenant is charged for, used or not.
- **Busy hours** (occupied). For each worker, the overlap of `admitted_at … (released_at or the end of the hour)` with the hour. A slot is held until release is confirmed, so a container still being torn down counts.
- **Peak workers.** The most workers held at one moment in the hour. A release and an admission at the same instant are a hand-over, not two workers.
- **Utilization.** Busy ÷ worker hours. It has no value for a tenant with no worker hours.
- **Unlimited time on the page.** The ledger offers 0 while a company has no limit, which would leave an unlimited tenant with no worker hours and no utilization. The page counts that time's busy hours as its worker hours instead, so it shows as fully used. The stored rows keep the ledger's number; the page splits a day the limit was set or cleared on by `unlimited_seconds ÷ (hours × 3600)`, so busy time on such a day is attributed in proportion rather than by the hour.
- **Wait.** `admitted_at − created_at` for each admission granted in the hour. A session still waiting is counted as queued only.
- **Outcome.** Sessions of type `agent_session` or `workflow_step` (`AnalyticsPeriod::USAGE_SESSION_TYPES`), counted in the hour of `finished_at`: succeeded is `finished`, failed is `failed`. A `cancelled` session is neither.
- **Periods.** Hours are UTC. Weeks start on Monday, as in the mock-up. Because the stored grain is the hour, moving the report to another time zone later only shifts the day boundary; nothing is re-measured.

## 4. Data model

`company_usage_hours`: one row per company per closed UTC hour, unique on `(company_id, period_start)` and indexed on `period_start`.

| Column | Meaning |
| --- | --- |
| `limit_min`, `limit_max` | The smallest and largest limit in the hour, over the seconds it had one. Null if it had none. |
| `unlimited_seconds` | Seconds of the hour with no limit. |
| `offered_seconds` | Copied from `company_capacity_usages` for the same hour, or 0 if there is no row. |
| `billing_class` | Why the hour is or is not billed (§6). |
| `occupied_seconds`, `peak_workers` | Busy worker-seconds and the peak. |
| `sessions_queued`, `sessions_admitted` | Admissions created in the hour; admissions granted in it. |
| `wait_seconds_total`, `wait_seconds_max` | Over the admissions granted in the hour. |
| `sessions_succeeded`, `sessions_failed` | |
| `computed_at` | |

A row is written for every `active` company every hour, used or not: an idle hour of a paying company is still an hour it was billed for. A suspended or archived company gets a row only for an hour in which something of it still ran. Volume is companies × 8,760 rows a year.

**Separate from the billing ledger on purpose.** `company_capacity_usages` stays the ledger the free allowance is counted from and the Billing tab reads. Billing runs as one attempt per hour because AWS Marketplace double-bills a retry; a reporting bug must never be able to fail that run, and measuring an hour again must never change a billed number. So the report copies `offered_seconds` from the ledger instead of measuring it again, which also means filling in history never has to rebuild billing ceilings that are not stored.

Two indexes were added for the rollup's reads: `session_admissions.released_at` and `terminal_sessions.finished_at`.

## 5. Rollup

`Usage::HourlyRollup.call(from:, to:)` measures closed hours and upserts their rows. It is pure over the database, so measuring an hour again rewrites the same row. It works a day at a time: one query each for the admissions overlapping the day, the sessions that ended in it, the ledger rows and the limit changes, then every hour of the day in memory.

- `usage_rollup_workflow` runs at `10 * * * *`, five minutes after metering so the ledger row exists, with overlap skipped. Unlike metering it retries.
- **Each run measures the hours not yet measured, and the last three again.** Remeasuring the trailing hours picks up a ledger row written late and any transition committed after its hour closed. It keeps the hour's billing class (§6). Measuring from the last measured hour means a run after the worker was down fills in the hours it missed.
- **History needs no backfill step.** On the first run the table is empty, so the run measures every hour since the first session admission or the first metered hour, whichever is earlier. No migration and no button are involved. A migration was rejected because it would carry app code that `db/migrate` has to keep replaying from zero (`SchemaParityTest`), and because a production deploy should not wait on a data job.
- **Rebuilding after a fix to the rollup:** start `usage_rollup_workflow` with `{"from_hour": "<ISO hour>"}` (and optionally `to_hour`) from the Temporal CLI or UI. It measures that range again, and leaves the billing class of every hour already measured.
- **What history exists.** Busy hours, peak and wait exist from 2026-09-25 (#325), when every session started having an admission row. Worker hours exist from the hour metering first ran in each environment (production: 2026-09-30). Outcomes are counted from the same start, since earlier hours are not measured. The billing class of a history hour is the company's class at the time of the first run, since no history of it is kept; hours measured since carry the class they closed with (§6).

## 6. Billing class

Computed when a row is first written, about ten minutes after its hour closed, and kept when the hour is measured again; the first rule that matches wins. The rules read the company as it is at that moment, and the trailing runs come back up to three hours later, so rewriting the class gave the hours just before a trial converted or a subscription ended the class that followed. A migration gave the hours measured before that change the class on the row computed first after their end, which is the company's class when they closed.

| Class | Rule | Shown as |
| --- | --- | --- |
| `not_metered` | `self_hosted` deployment | Not metered |
| `inactive` | The company is suspended, archived or pending deletion | Inactive |
| `paying` | `aws_marketplace` deployment: every active company is billed | Paying |
| `managed` | `managed_by_aixle` | Free · managed |
| `blocked` | `billing_state = blocked` | Blocked |
| `trial` | `billing_state = trialing` | Trial |
| `unlimited` | No limit for the whole hour | Not billed · no limit |
| `no_customer` | Billable, but nobody to send the minutes to: AWS bills it (`billing_provider`) and it has no licence AWS meters (`active` or `ending`), or it has no `stripe_customer_id` (`Meter::Stripe` skips it) | Not billed · no payer |
| `paying` | Anything else | Paying |

A period shows the class of its last measured hour. `unlimited` and `no_customer` are a company running free without being managed, which §8 makes impossible from here on; they stay in the report, in red, so that a company that gets there anyway is seen.

## 7. The dashboard

`Admin::DashboardsController#show` is the root of `namespace :admin` and the first link in its navigation, so the dashboard sits inside the superadmin area with Administrate's layout.

- **Tiles.** Seven of them sit above the table, and where we host a Billing row under them (What we bill, below). Three describe the platform as it stands: active companies with their split by account status and type (§7, Account columns), active members, and active projects. Four describe the selected period, each with its change from the period before: average workers, worker hours, busy hours with the share of them not on a paid plan, and successful sessions with how many failed.
- **Average workers.** Added 2026-11-23, asked for to track how many workers we bill for as customers are added. It is the offered worker-seconds of the period divided by the period's measured hours, so it is the number an invoice charges for over those days (each invoice still runs on its customer's own monthly cycle, so it does not line up with one invoice). The hours are the platform's, the most any company measured on each day, so a filtered view and a company created mid-period are both averaged over the same hours, and a period in progress over the hours measured so far. Each day's worker-seconds go to its billing class: paying, trial or managed, and `no_customer` or `unlimited` as a red "not billed" count. A company offered nothing in the period because it has no limit, which in `saas` only a managed company can be, counts at its peak workers instead, as leadership asked: it has no offered workers to average. Its change from the period before is a count of workers to a tenth, not a percentage.
- **Account columns.** Added 2026-11-10: the billing class answered three questions in one word, so the table shows three columns in its place, from `Billing::AccountClassification` on each company as it stands now, whatever period is selected. **Account status** reads `Company#billing_status` (active or cancelling → Active Customer, trialing → Trial – Active, `allowance` → Trial – Expired, `canceled` → Canceled Customer, `payment_failed` → Account Locked – nonpayment, `awaiting_subscription` → Pending activation), and a suspended or archived company is Inactive. **Account type** is `managed_by_aixle`. **Billing method** is `billing_provider` where we host, Self-Hosted – AWS Marketplace for every company of an `aws_marketplace` installation, and blank for a company nobody invoices: managed, not paying yet, or self-hosted. Stripe also needs a `stripe_subscription_id`: opening card entry creates the Stripe customer, which moves `billing_provider` to Stripe, before any card is given, so a trial that left card entry unfinished would otherwise read as billed by Stripe. Since 2026-11-13 the Companies tile is split by these columns too, so it and the table agree: paying (an Active Customer on a paid account that somebody invoices), trial, trial expired, pending, locked, canceled and managed. The billing class still drives the tile's "not billed" warning, the busy hours not on a paid plan, and a company's breakdown.
- **Account created, and filters.** Added 2026-11-12: the table shows the UTC day each company was created and sorts by it, newest first on the first click, so a new account is not lost among the others in alphabetical order. A row of filters under the toolbar narrows the table by account status, account type, billing method (including none) and a range of creation days: any value chosen within a field, every field set. Each filter is folded into a button that names what it is set to and opens a menu under it, one at a time, closing on a click outside or Escape. The filters and the name search narrow the table, its total and the tiles alike. The period tiles and their change are summed over the matching companies in both periods, and the Companies tile counts the matching companies with their split by account status and type. People and Projects always count the whole platform, and say so while a filter is set. The filtering lives in `filters.ts`.
- **Segment and Pending Deletion.** The account status also reads Active Internal or Active Partner for one of our own accounts or a partner's in good standing, and Pending Deletion for a company marked for deletion. A Segment filter (Customer, Internal, Partner) comes first in the row, and the page opens on Customer; clearing it shows every company. While only the segment narrows the page, the Companies tile takes its count from the server's per-segment counts, so companies not measured yet are still counted. The Companies tile counts internal and partner accounts in their own groups. An agency's copy has no Segment filter and reads every client in good standing as Active Customer. How segments are set and what Pending Deletion does: [account-segments-and-deletion.md](account-segments-and-deletion.md).
- **Layout.** Since 2026-11-23 (#307) the table leads with Utilization, Average wait and p95 wait after Company, the rest in their earlier order; one `COLUMNS` list in `Dashboard.tsx` drives the header, the rows and the total, so the three cannot drift apart. The table scrolls inside its own box, capped at the viewport's height, so its header stays at the top and the Company column on the left, each on an opaque background. The dashboard opens on the current week (the latest week with data when the current one has none yet); Custom still starts at the month to date. The explanation under the table is a folded "How to read this dashboard" section with headed groups (metrics, company attributes, filters and totals, periods), chosen over header tooltips because the island has no Mantine and most of it is not about one column; the "Measured through" line stays outside it.
- **The data.** The ERB view renders one mount point carrying it. `Usage::TenantReport` sums hours into one row per company per UTC day for the last 400 days, and counts the platform's size. The browser sums days into weeks, months and custom ranges and compares each with another stretch of days (Comparison, below).
- **Comparison.** **Compare with**, beside the period, sets what every change is measured against: the period before (the default, as in the mock-up), the same weekday of the previous week for a single day, or Custom, a start day the reader picks. A custom comparison is always as long as the period, because hours and sessions are sums, and it ends no later than the last whole day; the line under the dates names the days compared. A period still in progress is compared with the same number of days, the last of them only up to the hour measured so far: eighteen hours of today set against the whole of another day would read as a fall in everything summed. A shorter month before is compared whole. Whole days cannot give a part of one, so the page fetches that day's first hours, `GET /admin/dashboard/first_hours.json?day=&hours=` (`Usage::TenantDays`, which the report's own rows come from too), and shows no change until it has them.
- **The view in the URL.** Added 2026-12-02: the period, every filter and the sort live in the page's query, so a reload or a copied link opens the same view: `grain` (`day`, `month` or `custom`; the week is the default and is left out), `period` (only once one is picked from the list, so a plain link keeps following the current one), `start` and `end` for a custom range, `compare` for a comparison other than the period before (`last_week`, or the day it starts on), `q` for the name search, `status`, `type` and `billing` once per chosen value (`billing=none` for no billing method), `created_from` and `created_to`, and `sort` as `<column>.<asc|desc>` (`createdAt.desc`; the default, Company ascending, is left out). A value the page could not have written reads as its default. The island writes the query with `history.replaceState` 300 ms after the last change, keeping the entry's state, where Turbo holds the restoration id that Back needs; the delay is because Safari refuses more than 100 such calls in 30 seconds. An opened company stays out of it. The reading and writing live in `urlState.ts`.
- **Columns.** A Columns menu at the right of the filter row hides the columns a reader does not need, in groups (queue, account, hours, money, workers, sessions); Company always stays, and the menu offers only the columns this copy has. The choice is kept in the browser's `localStorage`, one for our copy and one for an agency's, as the list of hidden columns, so a column added later shows. It is not in the URL, so a shared link opens on the sender's period and filters with the reader's own columns. A hidden column leaves the total too, and a sort by it goes back to Company. The menu is `ColumnPicker.tsx`, the storage `columns.ts`.
- **Channel and the agency copy.** Added 2026-12-08 (#1049, [agency-partners.md](agency-partners.md) §8): the table has a Channel column and filter, the agency a company came through or Direct, and once any company in the report came through an agency the period tiles and Companies carry a line splitting them between Direct and agencies (People and Projects are platform-wide counts and are not split). The same island is the agency console's dashboard (`variant="agency"`): the agency's clients for the days they were attached, without the account type, billing method and channel, with an eighth tile and a last column for the model cost of the sessions the agency's own people ran, from the report's `agency_costs`.
- **What we bill.** Finance sets the dashboard against the Stripe and AWS Marketplace reports, and worker hours count from the moment a company runs, trials and managed companies included. Where we host, our copy splits worker hours four ways, per company and in the total, and a Billing row of tiles under the summary sums them; the Worker hours tile names the split.
  - **Billable hours** are the ledger's: each provider's share of an hour as `CapacityMeter#claim` froze it in `capacity_meter_reports.breakdown`. An hour counts where the row's `receipts` say the provider took it for that company: Stripe's name the company, AWS's its licence. The row's state does not matter, since receipts are kept when another company's or licence's part of the row fails. Whether the company has a Stripe customer today is not asked, because `Meter::Stripe` sends nothing for a company without one, and an hour from before it had one stays unbilled. A Stripe row from before receipts were kept counts when it is `reported` and says it left nobody unbilled; the rows sent for only some of their companies were given receipts by a migration. The time Aixle carried a company is never billed, even in the hour the mark is removed (`billing_provider_since`). Neither reads the rollup's class, which is set once for the whole hour and so cannot split the hour a company's state changes in. Offered seconds are not used, because the part of an hour before a company started paying is offered and never billed. AWS still rounds each hour down to whole minutes and Stripe an invoice down to whole hours, so a bill can come out slightly lower. The tiles split them, and the revenue, between Stripe and AWS.
  - **The last usage of a subscription that ended** never reaches the ledger, so `Usage::BilledSeconds` adds it: `billing_cancellations.final_usage` of a settled cancellation (`Billing::FinalUsage`, a move from a card to AWS Marketplace included), except an hour the ledger already counts, and the minutes `Billing::MarketplaceFinalMeter` sent, by AWS's receipt so a repeat counts once. AWS's receipts do not name their hour, so those minutes go on the day of the event that closed the licence.
  - Set against the providers' reports, a month still differs by what the ledger does not hold or the dashboard has no row for: a deleted company's hours (its usage rows go with it, and its licence loses its company); the last usage of a cancelled card whose settlement failed, since what Stripe counted of it is unknown; and the hours on either side of the month that AWS counts in a different month from the UTC day.
  - **Trial** and **managed hours** are the worker hours of the hours of those classes, summed by the hour (`Usage::TenantReport`), so a company that starts paying at noon keeps its morning as trial. The hour a trial converts in has the class `paying`, and so can the hour before it, so the trial's part of such an hour is taken from `company_billing_state_changes`. Each is capped at what the ledger left unbilled, so the four always add up to the worker hours.
  - **Not billed hours** are the rest, in red: a company running free without being managed, and the managed part of the hour a company with a running subscription is taken off Managed by Aixle.
  - **Expected revenue** is billable hours × `PRICING_QUEUE_HOURLY_RATE`, gross (before the AWS Marketplace listing fee) and at list price only, to set against what the providers charge: a gap is a reason to look. **Managed cost** is managed hours at the same price, what the capacity we give away is worth; it is never added to revenue.
  - The report sends the rate (`pricing.worker_hour_rate`) and the per-day `billed_stripe_seconds`, `billed_aws_seconds`, `trial_seconds` and `managed_seconds` only to our copy in `saas`. An agency is not told them, and neither is the operator of a self-hosted or AWS-installed copy, whose invoices are not priced at our list price. Changing the rate needs a restart, not a rebuild. The Average workers tile still splits by each day's class.
- **The island renders no Mantine.** `entrypoints/admin_dashboard.tsx` mounts React without `MantineProvider` and without Mantine's global CSS, which would restyle Administrate's chrome. The code lives in `app/frontend/shared/components/TenantDashboard/`: the aggregation and comparison in `aggregate.ts`, the filters in `filters.ts` and `FilterBar.tsx`, the tiles in `Tiles.tsx`, the table in `Dashboard.tsx`. Its CSS module scopes every rule under `.root`, a class above Administrate's element selectors and its `[type=button]:not(.link):hover`.
- **The admin's theme.** `app/views/administrate/application/_stylesheet.html.erb` loads `entrypoints/admin.css` and the brand fonts after Administrate's own stylesheet on every admin page. That skin gives the admin the Aixle Flow light theme: Inter, the orange accent for links, buttons and the active navigation entry, Primer-like neutrals, rounded cards, and the logo at the top of the navigation. With no Mantine to inject them, the skin declares the light-scheme `--app-*` tokens it and the dashboard use. `test/config/admin_skin_tokens_test.rb` fails when one of them differs from `mantineTheme.ts`, or when either file uses a token the skin does not declare.

| Mock-up column | Here | Note |
| --- | --- | --- |
| Worker hours | Worker hours, and Busy hours beside it | A paying tenant is billed for capacity offered, not used, so both are needed. |
| Min / max workers | The limit's min and max (∞ when unlimited), and Peak workers | The mock-up reads like an autoscaled pool; ours is a configured limit, and the actual concurrency goes beside it. |
| Utilization % | Busy ÷ worker hours | |
| Average / max wait | Average and p95 admission wait | The p95 replaced the maximum on 2026-10-30, which one outlier decides (§7.1). |
| Successful / failed sessions | `finished` / `failed` | |

### 7.1 A company's breakdown

Added 2026-10-30. The table raised a question it could not answer: a company with low utilization whose sessions still waited for long stretches. On production every hour with a wait over 30 s had its peak at the limit — the queue was full in working hours and empty at night, and a period's utilization averages the two. Leadership then asked for the wait measured from the moment an item joins the queue, for how many items stood ahead of it, and for the p95 wait rather than the maximum, which one outlier decides.

The company's name in the table opens a dialog for the selected period. It fetches `GET /admin/dashboard/companies/:id.json?from=&to=` (`Admin::DashboardCompaniesController`), which `Usage::CompanyBreakdown` answers from the admissions themselves: a percentile and a queue position cannot be summed from hours. Every aggregate is computed in Postgres, so a year of a busy company never reaches Ruby.

| Figure | Definition |
| --- | --- |
| Wait | `admitted_at − created_at` of each project session admitted in the period. The admission is created the moment the session joins the queue (`SessionService` enqueues and drains back to back), so this is already the wait from joining. |
| Waited | A wait over 30 s. Anything shorter was granted on the first drain after it joined. |
| Percentiles | Average, median, p90, p95, p99 and max of every session's wait, and p95 among only those that waited. p95 over all sessions alone hides a queue that most sessions skip: when only a few percent of a company's sessions wait, p95 reads a second or two however long those few waited. |
| Already waiting | For each session, how many of the company's sessions — and of its project's — were waiting when it joined. A running sum over join and leave events: leaving sorts before joining at the same instant, simultaneous joins go by id, and sessions waiting across the start of the period count. |
| Per workflow run | A run queues once per step, each time at the back of the line, so its wait is the sum of its steps' waits. |
| Time at capacity | The share of the hours the company had workers (`offered_seconds > 0`) during which every one was held at once. A sweep over admit and release events, with each hour's start as an event too, so a stretch is always read against its own hour's offered workers. An hour's peak would not do: with a limit of one, any session at all makes the peak the limit. |
| Waits that began at capacity | Of the sessions that waited, how many joined while every worker was held. The rest waited for their project's limit. |
| Waits by day | Each of the viewer's days, in the time zone the browser reports, by the day a session joined the queue: how many waited, out of how many, and that day's p95. The range is still UTC days, so a day at either end of it can hold only part of itself. A day opens into its own 24 hours (`GET /admin/dashboard/companies/:id/hours.json?day=`), which add up to exactly that day. A chart of hours of the day averaged over the period was tried first and dropped: it averages the bursts away again, the way utilization does. |
| Waits by hour of the day | Added 2026-11-02, when a company's p95 for the period hid a busy hour of the working day. Each hour of the viewer's day over every day of the period, or of the one day opened: how many sessions that joined the queue in that hour waited, out of how many, and their p95. Postgres converts each timestamp to the viewer's zone, so a daylight-saving change inside the period lands on the right hour; an unknown zone reads as UTC. By the hour a session joined, not the one it started in, because the question is how long a session started at ten waits. |
| Projects | Each project's sessions, waits and longest line, with its queue limit — its reservation or the default — as it stands now. |

A company with no worker limit in the period gets no utilization: nothing capped it, and its waits come from its projects' limits alone.

**The table's p95.** For the same reason the table's wait column is the p95 rather than the maximum, and it is not in the page's data either. For the selected period, and for the period it is compared with, the page fetches `GET /admin/dashboard/waits.json?from=&to=` (`Usage::TenantWaits`): every company's p95 over the sessions admitted in those days, the same sessions the breakdown counts. The comparison with a period in progress adds `&hours=`, which cuts the last day like the rest of its figures. Each range is fetched once while the page is open. An agency's copy (`Web::Agency::DashboardCompaniesController`) counts each client only on its attachment days, for the p95 and the breakdown alike (agency-partners.md §8.1).

### 7.2 Outside the admin

Added 2026-11-18. People outside engineering — marketing, finance — asked for the dashboard, and the superadmin area is not somewhere to let them in. The same page is served at `/dashboard` to whoever a superadmin marks a **dashboard viewer** (`users.dashboard_viewer`, off by default, a checkbox on the user in the admin, with a filter to list them). The admin keeps its own copy.

- **The same page.** `Web::DashboardsController` and `Admin::DashboardsController` both take their `show` from `TenantDashboard` and render `shared/_tenant_dashboard.html.erb`, so a change to the page or its report reaches both copies. Outside the admin it sits in `layouts/dashboard.html.erb`: Administrate's page shell and the admin's skin, with no sidebar, since there is nowhere else in the admin to go. A bar above the page holds the color-scheme switch, sign-out and a way back to the app.
- **Where its JSON lives.** The island reads `data-base` (`/admin/dashboard` or `/dashboard`) and fetches the p95 waits, a day's first hours, a company's breakdown and its hours under it. Both copies are served by `TenantDashboardCompanies`, included by `Admin::DashboardCompaniesController` and `Web::DashboardCompaniesController`. Only the admin's copy sets `data-company-records`, so a company opened outside the admin links to no admin record.
- **Who gets in.** `DashboardViewerOnly`: a stranger is sent to sign in, and a signed-in person without the flag gets the app's not-found page (`render_not_found`), as if there were nothing there. It is no company's data, so the company gates of the app — the workspace, its sign-in policy, its terms, its onboarding — are skipped. A superadmin is sent on to `/admin`, as from every other page of the app; an impersonated viewer is let in, so an operator can see what they see.
- **Finding it.** The user menu of the app links to it for a viewer (`currentUser.dashboardViewer`). A person signs in to the app as everyone does, which needs an active membership somewhere; a viewer with none is refused at sign-in like anyone else with none, so marketing and finance should be members of our own workspace.

## 8. Free means managed

Where we host, a company is paying, on a trial, blocked, or carried by Aixle (`managed_by_aixle`). Before this change it could also run free in two other ways, both through the admin:

- **Without a worker limit.** Unlimited is never metered. The admin required a limit when a company was created but not when it was edited, and a limit row could be deleted from the admin's list of limits.
- **`active` without a Stripe customer.** The admin form moved a company to `active` by hand, a path kept from before Stripe was wired up. The Stripe meter skips a company with no customer, so it ran free from then on.

Now:

| Path | Rule | Where |
| --- | --- | --- |
| Clearing the limit of a company that is not managed (company admin form, settings, console) | Refused: `is required for a company that pays — tick Managed by Aixle for one that does not` | `Company#session_concurrency_limit_is_a_positive_integer`, when the limit is assigned |
| Deleting a company's limit row (admin list of limits, console) | Refused | `SessionConcurrencyLimit#refuse_to_unbound_a_metered_company`, which already refused it on AWS Marketplace |
| Setting a company that is not managed running by hand (`active` or `trialing`) with no Stripe customer — typically letting a blocked one back in | Starts a new trial instead: `trialing`, `trial_started_at` now, and `Billing::Trial` counts the allowance from then, so the company runs again and needs a card once it is spent | `Admin::CompaniesController#update`. A form rule, not a model one: the Stripe webhook moves companies to `active` on its own terms. |

`db/migrate/20261019100200_mark_free_active_companies_managed.rb` flags, where we host, every `active` company that is not managed but has no limit or no Stripe customer. Such a company already runs free; the flag makes that deliberate, and nothing it can run changes. Trialing and blocked companies are left alone. An operator who would rather bill one unticks the flag, which starts it on the trial (#456).

`trial_started_at` is null for every existing company, so the allowance it is spending is still counted over everything it ever used. Only an operator's restart starts a count of its own; unticking Managed by Aixle still does not (#456).

Elsewhere nothing changes: self-hosted installations bill nobody, and AWS Marketplace already required a limit for every company.

**Checked against production on 2026-10-19** (read-only `psql`): the deployment is `saas`, every one of its six companies is managed, so the migration flags none; no company is trialing or blocked without a limit; the first rollup run reaches back to the first admission on 2026-09-05, about 6,200 rows from 24,800 admissions; the two new indexes go on tables of 25 MB and 242 MB, built concurrently.

## 9. Verification

Model, service and activity tests cover occupancy and peak, waits, agent logins, outcomes, limits, every billing class, idempotency, the closed-hours rule and catching up on unmeasured hours. The workflow is run through the time-skipping test server. Request and model tests cover the dashboard and the rules of §8. Vitest covers the period and comparison arithmetic, the filters, the tiles and the table's behavior.

On a local stack seeded with nine companies across the billing classes and seven weeks of queued sessions run through the real meter and the real rollup, the dashboard and the restyled admin were checked in a browser.

## 10. Not in this change

1. **Active people.** Adoption beyond sessions needs a record of who used the product on which day. Sessions cannot stand in for it: a run a schedule or a webhook started carries its trigger owner's `user_id` with nobody present, and `workflow_runs` does not record what started a run. The cheap way to record it is a `(user_id, company_id, day)` row written from the existing five-minute `UserSession#touch_if_stale!`, at most one write per person per company per day.
2. **Who changed a worker limit.** `company_capacity_changes` records when and the new value, but no actor and no source. Adding `actor_id`, `impersonator_id` and `source`, filled from `Current`, would make the history answerable.
3. **CSV export** — not needed while the page is live in the admin.
4. **Agent mix.** Sessions and busy hours by `agent_type` and model, read from `terminal_sessions` for the period.
