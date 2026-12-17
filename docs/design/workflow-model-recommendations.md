# Workflow model recommendations

Built. Where the build departs from the first proposal:

- there is no separate steps block: a step's difficulty is a tag on its row; the kinds of work the
  workflow needs are one line of chips above the tabs, and each step's under Why, with the
  classifier's probability; each runtime tab names that runtime's models per difficulty, and the
  Claude anchor models are named only under Why;
- a step whose current model does not fit is offered the cheapest model that does, marked "costs
  more", not only a "below the bar" mark;
- when no model of a runtime reaches a step's bar, the tab offers the runtime's strongest model,
  marked "below the bar";
- Use changes the step in the builder's editor, and Save keeps it, instead of a server-side step
  update;
- the window rates the editor's unsaved steps (`POST`), so only someone who can edit the workflow
  opens it.

A **Suggest models** button on the workflow builder. It opens a window that rates each step: how hard
it is and what kinds of work it needs. A tab per runtime then shows which of that runtime's models
fit each step, the cheapest first, and why. Applying a suggestion changes the step's model, the same
change a person makes in the step editor.

Three parts make the suggestion:

- a decision model that rates each step: its difficulty and sixteen kinds of work;
- a rule that turns the rating into a bar the model must reach and the kinds of work it must not be
  weak at;
- a scores file that rates every model on one scale from public benchmarks. How it is built and
  which benchmarks it uses: [model scores](./model-scores.md).

## 1. Decisions

- **The cheapest model that is enough, not the best model.** Public benchmarks rank a runtime's
  models in nearly the same order for every kind of task, so the best model is the same for every
  step (section 5). What changes from step to step is how much model it needs.
- **Every model is rated; nothing is hand-picked.** Every model a runtime offers is looked up in one
  scores file and judged by the same rule. A new model or a new runtime needs a regenerated file, not
  a new rule. A model the file does not know is shown as not rated and never suggested.
- **A tab for every runtime the person has connected**, not only the one the step runs on.
- **Bars named after models.** A simple step needs a model at least as good as Claude Haiku 5.5, a
  moderate one Claude Sonnet 5.5, a hard one Claude Opus 5.5. Each runtime's models are measured
  against those levels. The window names the anchors only under Why; a tab names its own runtime's
  models ("By difficulty: GPT-6.1 Terra for simple steps, GPT-6.2 Sol for moderate steps and
  GPT-6.3 Astra for hard steps").
- **Always a suggestion.** When no model of a runtime reaches a step's bar, the tab offers that
  runtime's strongest model, marked "below the bar", rather than nothing.
- **Cheaper, or enough, on the step's own runtime.** A step whose model is enough is offered only a
  cheaper one. A step whose model is below its bar, or weak at work that decides, is offered the
  cheapest model that is enough, marked "costs more". Real runs show no sign that a step fails more
  often on a lower rung (section 5), so this offer follows the bar, not the runs.
- **No rule for one runtime.** Kiro's models, like every runtime's, are judged only by the scores
  file and the step's rating.
- **No key, no button.** The feature needs a classifier API key. A deployment without one does not
  show the button. There is no feature flag.

## 2. What the person sees

The builder (`BuilderPage`) gets a **Suggest models** button in its header, before History. It shows
to someone who can edit the workflow, on a deployment with a classifier key. It opens a wide modal:
one list per runtime, each row the change it suggests, the reasons one click away.

```
 Model suggestions · Dev pipeline
 The cheapest model that is enough for each step, judged from the step's text. How it works
 WHAT THIS WORKFLOW NEEDS                               ● decides: a model weak at it is ruled out
 (● Coding 2 steps) (Writing 2 steps) (Tool use 1 step) (Long autonomy 1 step) (Reasoning 1 step)
 [ Claude Code  2 cheaper ]  [ Codex ]  [ Grok ]                              Connect more runtimes
 2 of 4 steps can use a cheaper Claude Code model. 1 step needs a stronger one. [Use all 2 cheaper]
 By difficulty: Haiku 5.5 for simple steps, Sonnet 5.5 for moderate steps and Opus 5.5 for hard …
 ─────────────────────────────────────────────────────────────────────────────────────────────────
 # Step                        Now → suggested              $ per 1M tokens
 1 Triage the card  simple     Sonnet 5.5 → Haiku 5.5       $4.00 → $0.20 −95%     [Use Haiku 5.5]
   ▸ Why
 3 Review the PR  moderate     Haiku 5.5 · below the bar    $0.20 → $4.00          [Use Sonnet 5.5]
   ▸ Why                       → Sonnet 5.5                 costs more
 4 Post the summary  simple    Default (Sonnet 5.5)         $4.00 → $0.20 −95%     [Use Haiku 5.5]
   ▸ Why                       → Haiku 5.5                              also pins it to Claude Code
 NO CHANGE · 1 STEP
 2 Implement  hard             Opus 5.5                     already the cheapest that is enough
 ─────────────────────────────────────────────────────────────────────────────────────────────────
 Use changes the step in the editor; save the workflow to keep it. A step you change is pinned …  [Done]
```

**What this workflow needs.** Above the tabs, since it does not change with the runtime: a chip for
each kind of work some step needs, by group, with how many steps need it; a dot marks a group that
decides for at least one step. Groups that decide come first, then the ones more steps need. Clicking
a chip marks its steps in the list below and names them with the classifier's probability that each
needs it ("Coding: step 2, 96% sure · step 3, 81% sure"); clicking it again clears the mark. When no
step needs specialist work, the line says the difficulty alone decides.

**Tabs.** One per runtime the viewer has connected, in the viewer's runtime order, each with the
number of cheaper suggestions for the steps that run on it. A link beside the tabs goes to the
profile, where more runtimes are connected.

**Summary.** Under the tabs, one sentence: how many of the runtime's own steps can use a cheaper
model, and how many need a stronger one; on a runtime no step runs on, for how many steps one of its
models is enough. Under it, a line names the runtime's model for a simple, a moderate and a hard step
that needs no specialist work, merging the difficulties that share a model. **Use all N cheaper**
applies every cheaper suggestion for the steps that run on the tab's runtime; it shows when there
are two or more.

**Rows.** The steps with something to do come first, in workflow order; the rest follow under
"No change". A row shows:

- the step's name, its difficulty, and a folded **Why**;
- **Now → suggested**: on the step's own runtime, its current model (the credential's default model
  for a step that pins none), marked when it is below the bar, weak at a kind of work that decides,
  or not rated; then the suggested model, marked "below the bar" when none of the runtime's models
  reaches it. On another runtime's tab, the runtime the step runs on, then the suggestion;
- **$ per 1M tokens**: the blended prices of both, and how much cheaper the suggestion is. On another
  runtime's tab, the suggestion's price alone;
- **Use**, on the step's own runtime, when the suggestion is cheaper than the current model or the
  current model has no known price, or "costs more" when the current model does not fit. A step that
  is already on the suggestion says "already the cheapest that is enough"; a step whose model fits
  and has nothing cheaper says "no cheaper model is enough". On another runtime's tab, **Use on**
  moves the step there. A step that pins no runtime says the Use also pins it. After a Use the row
  says what changed, with Undo;
- a step the classifier could not rate says so in its row, with a Retry; the other rows still show.

**Why**, folded, starts with one sentence: what a step of this difficulty needs, which cheaper model
was weak at the work that decides, and, when the step is offered a stronger model, what its current
model lacks. Below it, two columns:

- **What the step needs**: each kind of work the classifier rated 0.7 or more, with that
  probability, the ones that decide (section 3.3) with a dot, the suggested model's level there, its confidence when not high, a weak
  mark, and the benchmark that weighs most, linked to its source's leaderboard;
- **Other models of the runtime**: those also enough, with their prices; the rest with their levels,
  grouped by why they were ruled out; those not rated; the bar's level and anchor, and the suggested
  model's level and how many benchmarks and sources it comes from. It links to how the models are
  rated.

**Use** sets `preferred_model` and `required_agent_runtime` on the step in the editor, the same
change a person makes with the step editor's pickers, and keeps `reasoning_effort` only when the step
stays on its runtime and the new model offers that level. Nothing is stored until Save; the footer
counts the steps changed, and says that a changed step is pinned: it runs only on that runtime and
model, and waits when the runtime runs out of quota instead of moving to the next runtime in its
owner's order.

## 3. How it works

### 3.1 The request

`POST /api/v1/projects/:project_id/workflows/:workflow_id/model_suggestions` takes the builder's
unsaved workflow (`aggregate`, as Save sends it), so the window rates what the editor shows. It
needs the right to edit the workflow (`ModelSuggestionsPolicy`), and changes nothing. The backend
(`ModelSuggestions::Suggester`):

1. **Lists the runtimes and their models**: the viewer's connected runtimes, each with its
   credential's model list (`CompanyMembership#agent_models_for_props`), the list the step editor's
   model picker shows. A runtime that lists one model several times (`claude-sonnet-5-5-high`,
   `-medium`) is judged once, under the plain id where there is one.
2. **Builds each step's text** (section 3.2).
3. **Reads the rating from the cache, or asks the classifier.** The cache key is a digest of the text
   and the question set's version (`ModelSuggestions::Kinds::VERSION`). Ratings live in the Redis
   cache store for 30 days; a failed rating is not cached. A step is asked again only when its text
   changes. Draft copies and duplicated workflows reuse the same ratings.
4. **Applies the rule** (section 3.3): the step's bar and the kinds of work that decide.
5. **Rates each runtime's models** from the scores file (section 3.4) and picks the cheapest that
   fits, and the runtime's model for each rung with no specialist work (the line under the tabs).

The answer carries, per step, the difficulty, the rung, the kinds of work rated 0.7 or more with their
probabilities, and a verdict for every rated model the viewer's runtimes offer. Per runtime and step
it carries the suggested model, the others that fit and the ruled-out ones with their reasons. `modelKeys` maps every
model id it may need (the runtimes' models, their default models, the models the steps pin) to its
entry in the scores file; `models` carries each entry once (level, price, the groups some step needs
with their evidence and source). It does not judge the steps' current models: the editor changes
them as suggestions are applied, so the window looks them up in `modelKeys` and the verdicts.

Classifier calls for the steps that are not cached run up to four at a time, with a 15-second timeout
each and two retries on rate limits and server errors (`faraday-retry`).

### 3.2 The classifier

**Input.** The step as its agent would see it:

- the workflow's name and description;
- the step's name and its rendered instructions (`InstructionReferences::Renderer`);
- the agent's persona;
- the sub-steps;
- the tools, skills and MCP servers the step gets, its own and the workflow's base ones, each with
  its name and description;
- the names of its expected outputs.

The text is cut at 60,000 characters. It never includes repository content, secrets or config item
values.

**Questions.** One request per step to [Jev](https://docs.typesafe.ai), a decision model that returns
probabilities rather than text. Difficulty is a Score question with three levels. It comes back as a
continuous expected level from 0 (simple) to 2 (hard), and the rule uses that number, not the
rounded level:

- simple: routine, few actions, little judgement; a small cheap model would do it;
- moderate: several actions and some judgement; a mid-tier model is enough;
- hard: long or open-ended, deep reasoning or debugging; needs a frontier model.

Each kind of work is a yes/no question that returns a probability:

| kind of work | scores group | can rule a model out | wording |
|---|---|---|---|
| writes code | coding | yes | Writing or changing source code, scripts or configuration in a repository, and making it work: running it, running tests, fixing what fails. |
| reads code | coding | yes | Reading and understanding existing code without necessarily changing it: reviewing a diff, tracing data flow, finding bugs or vulnerabilities in code, designing changes grounded in a codebase. |
| UI | frontend | yes | Building or specifying user interfaces: HTML/CSS, components, layout, visual design, UI specs and mockups. |
| desktop GUI | computer | yes | Operating a desktop GUI by clicking, typing and reading screenshots (not a browser driven from code). |
| browser | browser | yes | Driving a real web browser or browsing the web: navigating sites, clicking, filling forms, checking pages, web searches. |
| documents | docs | yes | Extracting information from documents that are not plain text: PDFs, images, screenshots, scanned or formatted files, spreadsheets. |
| data | data | yes | Querying or analysing data: SQL, analytics APIs, metrics, spreadsheets, statistics, comparisons over time. |
| security | security | yes | Security expertise: finding vulnerabilities, threat modelling, CVE triage, proofs of concept, patching vulnerabilities. |
| research | research | yes | Searching many sources and synthesising what they say into findings with citations. |
| tools | tools | no | Calling many different tools, APIs, CLIs or MCP servers in the right order is a main part of the work (not just reading the card and posting a comment). |
| writing | writing | no | The step's main output is text for people (a report, PRD, brief, announcement) whose value depends on how well it is written and structured. |
| facts | facts | no | Establishing facts from outside sources where a wrong or invented fact is the main risk: figures, citations, claims about companies, products or the world. |
| long inputs | longctx | no | Holding a very large input in mind at once: a whole codebase, a spec of dozens of pages, large logs or many documents together. |
| reasoning | reason | no | Hard multi-step reasoning: planning, prioritising under constraints, root-cause analysis, logic, weighing trade-offs. |
| domain work | work | no | Professional domain judgement: product management, business analysis, finance, legal, operations. |
| long autonomy | autonomy | no | Running for a long time alone: dozens of actions, often more than half an hour, with no person to ask, recovering from errors to finish the whole task. |

**Adapter.** The call goes through one app-owned client (`ModelSuggestions::Classifier`), with a fake
for tests (`FakeModelClassifier`). Another decision model with the same question types, such as Google's Gemini Decision 1,
can take Jev's place behind it.

**Cost.** Jev bills $0.042 per million input tokens, and output is free. The seventeen questions take
about 3.5k input tokens per step. A pass over every live step in production would cost well under a
dollar.

**Data.** Step text leaves Flow for the classifier's vendor. TypeSafe does not train on inputs. Zero
data retention needs TypeSafe's Custom plan, or the call can go through the Vercel AI Gateway, which
offers it per request.

**Key.** `JEV_API_KEY` in the environment. Without it the endpoint answers 404 and the builder does
not show the button.

### 3.3 The rule

**Rung**, from the difficulty and three of the kinds of work:

- **simple** when difficulty is under 1.0;
- **hard** when difficulty is 1.6 or more and the step either writes code with long autonomy (writes
  code 0.7 or more, long autonomy 0.5 or more) or needs security expertise (0.7 or more);
- **moderate** otherwise.

**Bar**: the level, in the scores file, of the rung's anchor model: Claude Haiku 5.5 for simple,
Claude Sonnet 5.5 for moderate, Claude Opus 5.5 for hard.

**Deciding kinds of work**: those rated 0.7 or more among the ones that can rule a model out. The
others still show on the step, but every current model calls tools, writes a status post and reasons
well enough for a step at its bar, so the difficulty covers them.

**A model fits a step** when its overall level reaches the bar and it is not weak in any deciding
kind of work. Weak means the bottom 40% of rated models in that group, at medium or high confidence
([model scores](./model-scores.md#7-weak)).

**Suggested**: the cheapest model that fits, by a 3:1 blend of input and output price, the stronger
one on a tie. A model with no price can fit, and shows under also fits, but is not suggested over a
priced one; when only models with no price fit, the strongest of them is. When nothing fits, the
runtime's strongest rated model is suggested and marked "below the bar".

With the scores file as generated for this design, a step that needs no specialist work gets:

| runtime | simple | moderate | hard |
|---|---|---|---|
| Claude Code | Haiku 5.5 | Sonnet 5.5 | Opus 5.5 |
| Kiro | Haiku 5.5 | Sonnet 5.5 | Opus 5.5 |
| Codex | GPT-6.1 Terra | GPT-6.2 Sol | GPT-6.3 Astra |
| Gemini CLI | Gemini 3.7 Flash | Gemini 4 Hydrogen | Gemini 4 Neon |
| Cursor | DeepSeek V4.1 Flash | Gemini 4 Hydrogen | Gemini 4 Neon |
| Copilot CLI | Haiku 5.5 | Gemini 4 Hydrogen | Gemini 4 Neon |
| OpenCode | DeepSeek V4.1 Flash | Gemini 4 Hydrogen | Gemini 4 Neon |
| Antigravity | Haiku 5.5 | Gemini 4 Hydrogen | Gemini 4 Neon |
| Grok | Grok 4.7 | Grok 4.7, below the bar | Grok 4.7, below the bar |

The models come from each runtime's public model list. In the app, the viewer's own model list
decides.

### 3.4 The scores file

`config/model_scores.json` rates every model on one scale. Per model: name, vendor, list price,
overall level with the number of benchmarks and sources behind it, the aliases a runtime may use, and
per capability group a level, a confidence, a weak flag and the benchmark that weighs most, with its
place and source. It also names the three anchor models and, per source, its name and the URL of its
leaderboard. [Model scores](./model-scores.md) has the method, the benchmarks and their sources.

**Finding a runtime's model in the file.** Runtimes report model ids in their own forms. The lookup:

1. lowercases the id;
2. drops a vendor or region prefix (`us.anthropic.`);
3. drops trailing effort, thinking, speed and date parts (`-high`, `-thinking`, `-fast`, `-20251001`);
4. writes a Claude version with a dot (`claude-sonnet-5-5` → `claude-sonnet-5.5`).

An id that still does not match is looked up in the file's aliases: names that cannot be derived,
such as `sonnet` or `amazon-ergo`. A model id that matches neither (`auto`, `default`, a Bedrock
inference profile ARN) is not rated.

The file is generated by scripts outside the app and committed when a vendor ships a model. A test
checks that it parses, that the anchor models are in it, that every model has a level and a category
map, and that every piece of evidence names a source the file lists. The lookup rule exists twice, in
the generator and in `ModelSuggestions::Scores.normalize`: a change goes into both.

## 4. Data model

No tables and no migrations. The classifier's ratings live in the Redis cache. The scores are a
config file. Use writes the step's existing `preferred_model`, `required_agent_runtime` and
`reasoning_effort` fields.

## 5. Evaluation

**Reference.** 58 steps from the public catalog templates (a dev pipeline, a security audit, CVE
scanning, PRD discovery, a GA4 report, onboarding). A frontier model labelled each step and picked a
model per runtime: "the model that will do this step reliably at the lowest cost". Its picks are one
model's judgement, not outcomes.

**The best model barely depends on the step.** Asked for the best model, the reference named Fable
5.2 for 57 of 58 steps in Claude Code and Opus 5.5 for all 58 in Kiro. Asked for the cheapest model
that is enough, it spread its picks across Haiku, Sonnet, Opus and Fable. So the useful question is
how much model a step needs.

**What did not work:**

- **The classifier picking the model.** Gemini Decision 1's direct choice settled on one middle model
  (Sonnet 5.5 for 50 of 58 steps) and matched the reference's model on 44% of step and runtime pairs.
- **Weighting capability scores** by sixteen capability probabilities. It recommended the most
  expensive model for most steps, and equal weights did as well as any profile: within a runtime the
  models rank almost the same in every capability.

**What did.** Difficulty plus a few heavy signals set the bar, and the cheapest model above it wins.
The table covers five runtimes (Claude Code, Kiro, Codex, Cursor, Gemini CLI). A pick counts as the
same rung when it and the reference's pick are nearest in price to the same rung's model:

| method | same model | same rung (of 290) |
|---|---|---|
| this rule, Jev's ratings | 116 (40%) | 155 (53%) |
| this rule, Gemini Decision 1's ratings | 116 (40%) | 155 (53%) |
| always the moderate pick | 70 (24%) | 95 (33%) |
| always the simple pick | 77 (27%) | 98 (34%) |

The two classifiers put a few steps on different rungs, yet score the same. Most misses fall in two
runtimes:

- **Codex.** The rule takes GPT-6.2 Sol where the reference took GPT-6.1 Sol, at the same price.
- **Cursor.** The reference often took a cheaper model than the bar allows.

The rule and its thresholds were set while looking at these steps, so the numbers flatter it.

**On real runs.** The rule ran over the live steps of every workspace that ran in the last 90 days,
and was compared with the model each run actually used:

- About a quarter of Claude Code runs used a stronger model than the rule recommends, mostly Opus where
  it recommends Sonnet. In our own workspaces it was about two in five.
- Failure rate does not separate the rungs. Claude Code runs below the recommended rung failed about
  as often as runs on it or above it, and a step that ran on both sides of its rung failed about as
  often on each. This is why a step whose model meets its bar is offered only a cheaper one.
- Most failures were not the model's: an expired login, a spend-limit dialog, a tool or MCP server the
  step needed and did not have, a credential the service refused.
- In Kiro, runs below the rung failed more often, but only on its non-Claude models. Why is not known,
  so the rule treats Kiro's models like any other.
- At list price, moving the runs above their rung down would cut Claude Code's token load by about a
  fifth.

These runs do not show that the cheaper model does the work as well: a completed step is not
necessarily good work. Section 7 has the check that would.

## 6. What it does not do

- It does not suggest a stronger model on the step's own runtime, nor a reasoning effort.
- It does not change a step until a person presses Use.
- It does not promise results: the window says the suggestion comes from the step's text, not from
  its runs.

## 7. Open questions

- **Check the work, not the failures.** Before launch, run a sample of steps on their current model
  and on the suggested one, and have a reviewer compare the results blind.
- **Runtimes not connected.** Their tabs could show the runtime's public model list, so a person sees
  what connecting it would give. The first version shows connected runtimes only.
- **When to classify.** On click, or in the background when a step is saved, so the window opens
  instantly.
- **Where the generator lives.** Outside this repository today. Moving it in would let anyone rebuild
  the scores file and check it.
- **For legal to assess.** Sending customer step text to the classifier's vendor; shipping a file
  derived from third-party leaderboards, some of which publish no open data licence.
