# Workflow model recommendations

Proposed, not built.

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
  against those levels, so the window can say "at least as good as Sonnet 5.5" in any tab.
- **Cheaper only, on the step's own runtime.** Real runs show no sign that a step fails more often on
  a lower rung, nor that it does better on a higher one (section 5). A step whose current model is
  below its bar gets a "below the bar" mark, not a suggestion to move up.
- **No rule for one runtime.** Kiro's models, like every runtime's, are judged only by the scores
  file and the step's rating.
- **No key, no button.** The feature needs a classifier API key. A deployment without one does not
  show the button. There is no feature flag.

## 2. What the person sees

The builder (`BuilderPage`) gets a **Suggest models** action. It opens a wide modal.

```
 Model suggestions · Dev pipeline                          From the step text, not from its runs
 ─────────────────────────────────────────────────────────────────────────────────────────────────
 Steps
   1 Triage the card      simple    needs ≥ Haiku 5.5    tools, writing
   2 Implement            hard      needs ≥ Opus 5.5     writes code ●, reads code ●, long autonomy
   3 Review the PR        moderate  needs ≥ Sonnet 5.5   reads code ●, reasoning
 ─────────────────────────────────────────────────────────────────────────────────────────────────
 [ Claude Code ]  [ Codex ]  [ Cursor ]
   1 Triage the card   Haiku 5.5  $0.20     now: Sonnet 5.5, fits          [Use Haiku 5.5]
   2 Implement         Opus 5.5   $8.00     now: Opus 5.5, fits
   3 Review the PR     Sonnet 5.5 $4.00     now: Haiku 5.5, below the bar
                       ▸ Why
```

**Steps.** One row per step:

- its difficulty, and the bar it sets ("needs a model at least as good as Sonnet 5.5");
- the kinds of work it needs, those rated 0.7 or more. The ones that can rule a model out (section
  3.3) are marked;
- "could not classify" when the classifier call failed. The other rows still show.

**Tabs.** One per runtime the viewer has connected, in the viewer's runtime order. A line under the
tabs says that more runtimes can be connected in the profile. In a tab, one row per step:

- **Suggested**: the cheapest of the runtime's models that fits the step, with its blended price;
- **Also fits**: the next few fitting models by price;
- **Now**, when the step runs on this runtime: its current model and whether it fits, is below the
  bar, is weak at a kind of work the step needs, or is not rated;
- **Use**: sets the suggested model on the step. On the step's own runtime it shows only when the
  suggested model is cheaper than the current one. On another runtime's tab it also moves the step to
  that runtime;
- **Why**, folded: the bar and the suggested model's level; for each kind of work that decides, the
  model's level there, its confidence and the benchmark that weighs most ("Vibe Code Bench: 10th of
  53"); the runtime's other models with the reason each was ruled out ("Haiku 5.5: below the bar",
  "DeepSeek V4.1 Flash: weak at reading documents"). It links to how the models are rated.

When no model of a runtime reaches a step's bar, the row says so and names the runtime's strongest
model.

**Use** sets `preferred_model` on the step, and `required_agent_runtime` when the tab's runtime is
not the step's pinned one. It clears `reasoning_effort` if the new model does not offer that level,
as the step editor already does when the model changes. **Use all** on a tab applies every cheaper
suggestion for the steps that run on that runtime.

A step that pins no runtime runs on the first runtime in its owner's runtime order. Using a
suggestion pins that runtime, and the row says so. A pinned step no longer moves to the next runtime
when the first one runs out of quota.

## 3. How it works

### 3.1 The request

`GET /api/v1/projects/:project_id/workflows/:workflow_id/model_suggestions` answers with the steps'
ratings and, per runtime, a row per step. Anyone who can open the workflow can call it. Use goes
through the existing step update, so it needs the right to edit the workflow. The backend:

1. **Lists the runtimes and their models**: the viewer's connected runtimes, each with its
   credential's model list (`CompanyMembership#agent_models_for_props`), the list the step editor's
   model picker shows.
2. **Finds each step's runtime and model.** The runtime is the step's `required_agent_runtime`, else
   the first in the viewer's runtime order (`Agents::RuntimeOrder`), as
   `SessionService#workflow_step_runtime` does for a run. The model is the step's `preferred_model`,
   else the default model of the viewer's credential for that runtime.
3. **Builds each step's text** (section 3.2).
4. **Reads the rating from the cache, or asks the classifier.** The cache key is a digest of the text
   and the question set's version. Ratings live in the Redis cache store for 30 days. A step is asked
   again only when its text changes. Draft copies and duplicated workflows reuse the same ratings.
5. **Applies the rule** (section 3.3): the step's bar and the kinds of work that decide.
6. **Rates each runtime's models** from the scores file (section 3.4) and picks the cheapest that
   fits.
7. **Compares with the current model**, on the step's own runtime.

The answer carries, per step, the difficulty, the bar's anchor model, the sixteen ratings and the
reason. Per runtime and step it carries the suggested model, the others that fit, the ruled-out
models with their reasons, and the current model's status. The rated details of each model the
answer names (level, price, the deciding kinds of work with their evidence) come once, in a separate
`models` map.

Classifier calls for the steps that are not cached run up to four at a time, with a 15-second timeout
each and two retries on rate limits and server errors (`faraday-retry`).

### 3.2 The classifier

**Input.** The step as its agent would see it:

- the workflow's name and description;
- the step's name and its rendered instructions (`InstructionReferences::Renderer`);
- the agent's persona;
- the sub-steps;
- the names of the tools, skills and MCP servers the step gets;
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
for tests. Another decision model with the same question types, such as Google's Gemini Decision 1,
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
one on a tie. A model with no price can fit, and shows under also fits, but is not suggested.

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
| Grok | Grok 4.7 | none reaches the bar | none reaches the bar |

The models come from each runtime's public model list. In the app, the viewer's own model list
decides.

### 3.4 The scores file

`config/model_scores.json` rates every model on one scale. Per model: name, vendor, list price,
overall level, and per capability group a level, a confidence, a weak flag and the benchmark that
weighs most. It also names the three anchor models. [Model scores](./model-scores.md) has the method,
the benchmarks and their sources.

**Finding a runtime's model in the file.** Runtimes report model ids in their own forms. The lookup:

1. lowercases the id;
2. drops a vendor or region prefix (`us.anthropic.`);
3. drops trailing effort, thinking, speed and date parts (`-high`, `-thinking`, `-fast`, `-20251001`);
4. writes a Claude version with a dot (`claude-sonnet-5-5` → `claude-sonnet-5.5`).

An id that still does not match is looked up in the file's aliases: names that cannot be derived,
such as `sonnet` or `amazon-ergo`. A model id that matches neither (`auto`, `default`, a Bedrock
inference profile ARN) is not rated.

The file is generated by scripts outside the app and committed when a vendor ships a model. A test
checks that it parses, that the anchor models are in it, and that every model has a level and a
category map.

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
  often on each. This is why suggestions on a step's own runtime only go cheaper.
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
- **Unpinned steps.** Using a suggestion pins the runtime, which turns off the move to the next
  runtime when quota runs out. The alternative is to suggest only for steps that already pin one.
- **Runtimes not connected.** Their tabs could show the runtime's public model list, so a person sees
  what connecting it would give. The first version shows connected runtimes only.
- **When to classify.** On click, or in the background when a step is saved, so the window opens
  instantly.
- **Where the generator lives.** Outside this repository today. Moving it in would let anyone rebuild
  the scores file and check it.
- **For legal to assess.** Sending customer step text to the classifier's vendor; shipping a file
  derived from third-party leaderboards, some of which publish no open data licence.
