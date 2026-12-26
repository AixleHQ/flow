# Getting started and the product tour

Built. Getting started and the tour are on for every company. Tour A tells one story, a company
researched into a one-pager from the welcome to the result. It relies on the `aixle/hello-flow`
template; where the catalog does not carry it, tour A is hidden and only viewers get a tour.

After onboarding a new member used to land on an empty project list with nothing to say where to
start. Now they land on **Getting started**, and from there a click-through **product tour** shows
how Flow works on a real run: install a template, run its workflow, watch the run, find the result.

## Library: Driver.js

The tour draws a mask over the page with a cut-out around one element and a popover next to it.

| Option | Licence | Verdict |
|---|---|---|
| **Driver.js 1.x** | MIT | **Chosen.** Vanilla JS with no dependencies and no React peer, so React 19 is no concern. An SVG overlay with a cut-out, a popover styled with our own CSS, and a mode that keeps the highlighted element clickable while the rest of the page is blocked. Pinned at `^1.10.2`. |
| Shepherd.js | AGPL-3.0 or a paid licence | Rejected: Flow is Apache-2.0 and distributed for self-hosting. |
| Intro.js | AGPL-3.0 or a paid licence | Rejected for the same reason. |
| React Joyride | MIT | Lags on React 19, brings its own floater styling and its own route handling. |
| Hopscotch | — | Unmaintained. |
| Our own overlay on a Mantine `Popover` | — | More code to own: cut-out geometry, scroll and resize, portals over drawers. |

Driver.js draws **one step at a time** (`driver().highlight(...)`); the step order, the page
changes and what is remembered belong to our engine. The library sits behind a two-method
interface (`TourHighlighter`: `show`, `clear`) in `shared/lib/productTour/highlighter.ts`, so it
can be replaced, and tests drive the engine with a fake.

## What a member sees

**Landing.** `AuthConcern#app_home_path` is the one place every landing goes through (after
onboarding, after sign-in, after a step-up). It returns Getting started while
`CompanyMembership#getting_started_pending?` holds: onboarding is complete and the member has
not finished the tour for their role. Finishing covers skipping.

**Getting started** (`GettingStarted/GettingStartedPage`, `company_getting_started_path`) is in no
menu and no sidebar. Its layout is direction A2 · List of the design in task #358: "Welcome to Flow,
<first name>", a subtitle for the member's state, then one column of cards, each with a
theme-aware SVG illustration (`GettingStarted/components/Illustrations.tsx`, drawn with the app's
colour tokens). A member who can write sees:

- **Start here**
  1. **Connect an agent** links to Profile (**Connect agent**, the primary action). Once an agent is
     connected it shows a **Connected** badge and **Manage agents**, and fades until hovered.
- **Then explore**
  2. **Take the product tour** starts tour A; absent when Hello Flow is not in the catalog. It says
     what the tour builds and how long it takes (13 steps, about five minutes, three of them while
     the agents work). Once the member's tour is finished it shows **Completed** and **Replay tour**;
     finishing and turning the tour down are recorded the same way, so both read Completed.
  3. **Browse templates** opens Templates; the primary action when there is no tour.
  4. **Build your own**: **Build with AI** posts to `getting_started/build_with_ai`, which opens AI
     Builder in the member's newest project or, with none, creates "New Project" (numbered when the
     name is taken in the company) first; **Set up Personal MCP** opens the Profile MCP tab.

Until an agent is connected the tour, **Browse templates** and **Build with AI** are disabled, with
"Connect an agent first" beside them and on hover. **Set up Personal MCP** stays open: it needs no
agent of Flow's. The sidebar's **Build with AI** (`AiBanner` in `AppSidebar`) waits for an agent the same way,
on every page.

A viewer sees only the tour card, always enabled, with what the tour covers; it starts tour B. Its
illustration leaves out the "Run it" tip, since a viewer's tour runs nothing.

At the bottom, **I'll explore on my own** records the tour as finished, so Getting started stops
showing up, and goes to Projects. It is the one way to turn the tour down for good.

**User menu.** **Start product tour** sits after Send feedback. It starts the
tour for the member's role from its first step, restarting a running one. While the tour is paused
it reads **Continue product tour** and resumes it. For tour A it is
disabled while no agent is connected or Hello Flow is not in the catalog, with the reason under
the label.

## Server side

| Piece | Where |
|---|---|
| Finished tours | `company_memberships.product_tour_a_finished_at`, `product_tour_b_finished_at` |
| Existing members | two data migrations settle who is sent to Getting started: a member who can open at least one project of the company (as its owner, on the project, or by role) counts as having finished both tours; a member who can open none is shown it like a new member, until they finish or turn down their tour. A tour someone finished or turned down themselves stays finished |
| Rules | `CompanyMembership#product_tour_variant` (viewer: `b`, anyone else: `a`), `#getting_started_pending?`, `#finish_product_tour!` |
| Getting started | `Web::Company::GettingStartedController#show`, `#build_with_ai` (the project-create rule: a viewer is refused) |
| Finishing | `PATCH company/:slug/product_tour` with `{ variant }`, `Web::Company::ProductToursController`; a viewer may, it is their own record |
| Run status | `GET …/workflow_runs/:id/status` → `{ id, state, finished, auth_pause }`, a project read like the run page; `auth_pause` is `{ agent_type }` while a step waits for its agent's refused login to be renewed, else `null` |
| A card's run | `GET …/workflow_runs/latest?task_id=` → the newest run of that card in the same shape, or `null` before the trigger has made one; a project read |
| Shared prop | `currentUser.productTour`: `{ variant, aFinished, bFinished, helloFlowAvailable }` |
| Catalog check | `ProductTour.hello_flow_available?`, cached ten minutes because the user menu reads it on every page |

Storing the finish per membership answers "the tour is shown once, but roles differ per company"
the way onboarding does: a viewer in one company is still offered tour A in a company where they
can run things, and a viewer promoted to employee has not finished tour A, so Getting started comes
back for them with every card.

## The engine

`shared/lib/productTour/`, mounted once in `entrypoints/application.tsx` around the Inertia app:
the `withApp` tree is the only one that outlives page visits (layouts remount on each).

- `tours.ts` declares the steps: the Inertia page each one is on, its `data-tour` target, how it
  advances (`click`, `next`, `finish`), its copy, and what Next visits.
- `ProductTourProvider` follows the pages with `router.on('navigate')` (it sits above the page
  context, so `usePage` is not available) and takes the boot page from the page JSON. For each step
  it waits for the page, waits up to 5 s for `[data-tour=…]` with a `MutationObserver`, and has the
  highlighter draw it with the step's place in the tour ("3 of 13") and a close button.
- A Next step also moves on with the right arrow key, unless the focus is in a field.
- A `click` step has no Next button: the highlighted element stays clickable, the rest is blocked,
  and the tour moves on when the click's page arrives (at once when the next step is on the same
  page, such as Add task opening its drawer). The step it waits for is written to `localStorage`
  too, because the template page's Install is a plain link and loads a whole page.
- An `appear` step has no Next button either: the member works inside the highlighted element (types
  a card's title, drags the card) and the tour moves on when a selector first matches, such as a card
  inside the column bound to a trigger. A card being dragged is marked `board-card-dragging`, so the
  tour waits for the drop, not the drag over the column.
- Progress (`variant`, step, the project and run it picked up) lives in `localStorage` under
  `product-tour:<user id>:<company id>`, so a paused tour survives signing out and a shared browser
  keeps each membership's tour apart. A tour running in two tabs at once shares that record.
  The server only learns the finish.
- **Closing a popover pauses the tour; it does not finish it.** Every step used to carry **Skip
  tour**, which finished the tour and with it Getting started: an exit on every step that members
  took and could not undo. Now the close button stores the page the step was on and shows "Tour
  paused" with a link to Getting started. There the tour card offers **Continue tour** (with the
  step it stopped at) and **Start over**; the user menu offers **Continue product tour**. Either one
  reopens the stored page, and the step starts once that visit has ended. Turning
  the tour down for good happens once, on Getting started (**I'll explore on my own**).
- A missing target shows a centred popover with **Skip this step** where the next
  step can be reached without the click, instead of hanging. The step keeps watching for its
  target and highlights it once it appears: a step after a full page visit (the board reloaded
  with the card's drawer) can start looking before the visit has landed.
- Before a step that points into the sidebar, an `product-tour:expand-sidebar` window event makes
  `AppSidebar` expand itself and every group.
- The progress counts **story steps** (`chapter`), not highlights: "9 of 13" stays up while the
  sidebar walk moves through six items.
- A `modal` step is a Mantine dialog the provider renders instead of a popover, for the welcome and
  the recap, which carry buttons, a diagram and links.
- A step says where its popover sits (`side`, `align`), so the popover does not cover what it explains.
- While a tour is on screen the run page shows a live session as one line ("Session 1 of 2: Research
  the company is at work.") with **Show details** for the terminal: a newcomer does not need the
  agent's raw prompt and permission flags. The Mode and Sessions figures of every run explain
  themselves on hover.
- The tour asks pages to act through window events (`TOUR_EVENTS` in `tours.ts`): fill the new card's
  title, move the newest card into the trigger column (the same move as a drop, through
  `useBoardDnd#moveTask`), open and close the user menu, close the asset preview. A step's buttons
  send them, and `enterEvent` / `leaveEvent` send them as the step comes and goes.
- A `follow-run` step reads `data-task-id` off the card that entered the trigger column, asks for the
  card's run until the trigger has made it, then opens the run page. A `run` step polls the run's
  status until it ends and only then offers Next. While a `watchRun` step is up, the run's state sits
  in the corner, above the tour's overlay.
- A run whose agent's login is refused pauses until the member signs in again. The `run` step and
  the corner say so and offer **Sign in again** (the profile's sign-in for that agent); once the run
  resumes, they go back to waiting.
- While a tour is on, the run page shows a one-line status instead of the terminal, and its session
  cards start folded: an open card's prompt runs the step 8 highlight far below the screen.

### Tour A

One running example through 13 story steps: the member sets up a small assistant that researches
a company and makes a one-page profile. Hello Flow is started from the board, the way real work
starts (its first step fails on a run started by hand), so the member adds a card and moves it into
the column with the trigger.

| # | Step | Page | Target | Advance |
|---|---|---|---|---|
| 1 | `a-welcome` | Projects | — (dialog) | **Show me**; **Skip tour** pauses |
| 2 | `a-templates` | Projects | `nav-templates` | click |
| 2 | `a-hello-flow` | Templates | `template-card:aixle/hello-flow` (the whole card is a link) | click |
| 3 | `a-inside` | Template | `template-parts` | Next |
| 3 | `a-install-link` | Template | `template-install` | click |
| 4 | `a-install` | Install | `install-submit` | click |
| 5 | `a-trigger` | Set up checklist | `setup-trigger-activate` | click |
| 5 | `a-trigger-on` | Set up checklist | `setup-checklist` | Next → board |
| 6 | `a-board` | Board | `board-add-task` | click |
| 6 | `a-title` | Board (drawer) | `create-task-form`, **Use dualbootpartners.com** | a `board-card` appears |
| 7 | `a-send` | Board | `board`, **Move to Researching** | a card appears in `board-trigger-column` |
| 7 | `a-starting` | Board | that card | its run exists → the run page |
| 8 | `a-run` | Run | `run-sessions` | Next |
| 9 | `a-nav-tasks` … `a-nav-agents` | Run | `nav-tasks`, `nav-workflows`, `nav-triggers`, `nav-sessions`, `nav-assets`, `nav-agents` | Next |
| 10 | `a-own-tools` | Run | `nav-own-tools` (Wrappers to Integrations) | Next |
| 10 | `a-wait` | Run | `run-sessions` | the run ends → **Open it** → board |
| 11 | `a-done-card` | Board | the card, in Done | Next → the card (`?n=`) |
| 11 | `a-assets-tab` | Board (card) | `task-assets-tab` | click |
| 11 | `a-picture` | Board (card) | `task-asset-image`, in the Assets tab the tour opens | click |
| 11 | `a-preview` | Board (preview) | `asset-preview` | Next (closes the preview) |
| 12 | `a-menu` | any | `user-menu`, opened by the tour | Next |
| 13 | `a-recap` | any | — (dialog) | Install another template, Build with AI, Set up Personal MCP, or the docs |

Before `a-board` and `a-send` the engine checks that an agent is connected; without one it points to
the agent setup ("Connect an agent to run") with **Open profile**. A run that fails or is cancelled
skips the result: `a-wait` says the card's comment explains why (a title that is not a company name
sends the card to Needs fixing) and goes on to the menu. The copy of `a-menu` leaves out Send
feedback where feedback is off.

The run is watched from `a-starting` on, for up to 15 minutes. While the tour is on screen the tour
itself tells the member that it ended; when it is paused, a toast says "Your one-pager is ready"
with **See the result**, which goes back to `a-wait` on the run page.

### Tour B (viewer)

Projects (`projects-list`) → the first project's board (`board`) → Sessions & Runs
(`sessions-list`) → "Ask an admin to give you edit access to run workflows". With no project, from
the projects page straight to the end.

## Where the build differs from the card

- **Step 4**: the template page's Install is a link to the install form, so the tour points at it
  first (`a-install-link`), then at the form's Install button.
- **Step 6**: the highlight is the whole Create task form, not the title field alone: the overlay
  blocks every click outside the highlight, and Create task has to stay clickable. The popover sits
  at the form's top, next to the field.
- **Step 10**: Wrappers to Integrations are wrapped in one element (`nav-own-tools`) so the tour can
  outline them as one block without Agents; Runners, after them, is left out.
- **Step 11**: the card opens through the board link (`?n=`), then the member opens the Assets tab
  and the picture themselves.
- **Menu entry**: a disabled Mantine menu item cannot show a tooltip (a disabled button swallows the
  pointer events), so the reason is written under the label.
- **Step 1** starts on the Projects page: starting a tour visits it first.
- A tour paused before task #484 named steps that no longer exist; it is dropped, and the member
  starts again from Getting started or the user menu.

## Not in this repository

**Hello Flow** lives in `AixleHQ/flow-templates` (`templates/aixle/hello-flow/`): a project
template with no secrets, integrations or repositories. Its board has To research, Researching,
Needs fixing and Done, with a `kind: column` trigger on Researching. Its two steps research the
company named by the card from verified sources, then lay out a one-page profile, saved twice and
attached to the card and in Assets: as a PNG, which the card's preview shows, and as HTML with
working links. It reaches installations through the hourly catalog sync; until then
`helloFlowAvailable` is false and tour A stays hidden. A self-hosted installation with no access
to the template repository is in the same position.

## Risks

- A refactor that drops a `data-tour` attribute breaks the tour silently: `tours.test.ts` checks
  that every target and page a step names exists in the source.
- The run spends the member's own tokens; a quota error makes the first experience a failure. The
  tour goes on to the menu after a failed run (see `a-wait`), and Hello Flow must stay small.
- The Create task drawer is in a Mantine portal under Driver's overlay. The highlighted form stays
  usable through the cut-out; the rest of the page is dimmed.
- Targets inside a drawer are highlighted while it slides in. Driver follows a moving target only
  during its own 400 ms animation, so the highlighter refreshes the cut-out on
  `transitionend`/`animationend` of the target or any ancestor, and once more after 500 ms.
- Hello Flow's research needs internet access in the agent's container.
