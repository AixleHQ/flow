# Model scores: method and benchmarks

Proposed, not built. Part of [workflow model recommendations](./workflow-model-recommendations.md).

Model suggestions rate every model on one scale, from public leaderboards. The ratings ship with the
app as one file, `config/model_scores.json`. This page says how the file is built and which
benchmarks go into it.

## What the file holds

For each model:

- its display name, vendor and list price per million input and output tokens;
- an **overall level**;
- per **capability group**: a level, a confidence (high, medium or low), whether the model is
  **weak** in the group, and the benchmark that weighs most in the model's rating, with its place
  ("Vibe Code Bench, 10th of 53");
- **aliases**: the model ids runtimes report that the app's id lookup does not map on its own.

It also names the three **anchor models** whose levels are the bars a step's difficulty asks for:
Claude Haiku 5.5 for a simple step, Claude Sonnet 5.5 for a moderate one, Claude Opus 5.5 for a hard
one. The file records when it was generated and the method version.

It covers the models Flow's runtimes offer, plus older models that steps still run on. A model it
does not know is shown as not rated and is never suggested.

## Method

### 1. Results

The scores come from public leaderboards ([sources](#sources)). Only boards that run the evaluation
themselves, or check what is submitted, count. Sites that copy other boards' numbers are read for
prices only. Left out:

- price, speed and usage metrics, which say nothing about the work;
- safety and propensity boards, which rate how safely a model behaves, not how well it does a task;
- a benchmark that rates fewer than four models.

Every model name is mapped to one id per model, so that `claude-sonnet-5-5`, `Claude Sonnet 5.5` and
`anthropic/claude-sonnet-5.5` are one model. Each benchmark keeps one result per model: the best it
reached at any reasoning effort, in any harness.

### 2. Capability groups

Each benchmark carries capability tags. A tag puts the benchmark into one of fifteen groups:

| group | what it covers | tags |
|---|---|---|
| coding | writing and editing code, competitive programming, terminal work | coding.agentic, coding.edit, coding.competitive, terminal |
| frontend | building user interfaces | frontend_ui |
| computer | operating a desktop GUI | computer_use |
| browser | driving a browser, web search | browser, search |
| tools | calling tools, APIs and MCP servers; customer-support flows | tool_use, tool_use.mcp, customer_support |
| research | deep research across many sources | research.deep |
| data | SQL, data analysis, spreadsheets | data.sql, data.analysis, spreadsheet |
| docs | reading PDFs, images and formatted documents | doc_parsing, vision |
| writing | creative and business writing, following instructions, other languages | writing.creative, writing.business, instruction_following, multilingual |
| facts | grounding, hallucination, knowledge | factuality.grounding, hallucination, knowledge |
| longctx | long inputs | long_context |
| reason | maths, science, general reasoning | reasoning.math, reasoning.science, reasoning.general |
| work | professional work: finance, legal, medical, economic tasks | economic_work, finance, legal, medical |
| security | finding and exploiting vulnerabilities | security |
| autonomy | long autonomous tasks, skills use | agent_autonomy, skills_use |

A benchmark with tags in two groups counts in both.

### 3. Pairwise comparison

Boards rank different sets of models: some only the top models, some only open-weight ones. Averaging
their scores or percentiles would reward a model for the board it happens to be on. So each
benchmark becomes a set of pairwise results: every model it ranks beats every model below it, and a
tie counts half.

A Bradley–Terry fit over all pairwise results of a group gives each model one strength. The level is
`1500 + 400 × log10(strength)`. On this scale 1500 is an average model, and a model 400 points higher
is expected to win ten times out of eleven. A weak prior, one virtual draw against an average model,
keeps a model with little evidence near the middle.

### 4. Weights

A benchmark's weight is:

```
freshness × verification ÷ benchmarks in its family ÷ sources that publish the same benchmark
```

| factor | values |
|---|---|
| freshness, by the date of its latest result | the last half year 1.0; the half year before 0.75; the year before 0.45; older 0.2; no date 0.6 |
| verification | run by the board 1.0; submitted and verified 0.9; mixed 0.7; self-reported 0.5 |
| family | a board and its sub-tasks are one family, so a board split into forty sub-tasks weighs as much as a board with one table |
| same benchmark on several sources | a benchmark that three sites publish counts once in total, not three times |

Within a benchmark the weight is spread so that every model it ranks gets the same total, whether the
benchmark ranks five models or a hundred.

### 5. Confidence

A model's level in a group is **high** confidence when it rests on ten or more benchmark families,
**medium** on four to nine, **low** on fewer.

### 6. Overall level

One Bradley–Terry fit over every benchmark of every group at once. Each group's benchmarks are scaled
so that every group carries the same total weight.

Two simpler ways were rejected:

- **The mean of a model's group levels**, over the groups where it has medium or high confidence. A
  model then skips the groups it has little data in, which are often the ones it is weakest in.
- **One fit without the scaling.** Coding has the most benchmarks and outweighs everything else.

Against the [Artificial Analysis Intelligence Index](https://artificialanalysis.ai/), which covers 23
of the models rated here, this method orders 16 of the 253 model pairs the other way round. The mean
of group levels orders 19 the other way round; counting thin groups as average, or shrinking them
toward the average, 26 and 32.

### 7. Weak

A model is **weak** in a group when it sits in the bottom 40% of the catalog models rated in that
group, and its level there has medium or high confidence. A low-confidence level never makes a model
weak: a model rated from one or two benchmarks is more often unlucky than bad.

### 8. Price

The vendor's list price per million input and output tokens. The suggestion compares models by a 3:1
blend of input and output price, the usual shape of an agent's traffic. Most runtime credentials are
subscriptions, so read the price as relative load on the quota, not as a bill.

## Limits

- A benchmark is not your step. The levels say how a model does on public tasks of a kind, not on a
  given workflow.
- The best result per model, in any harness, flatters a model whose vendor ran it in a tuned harness.
  A runtime's own harness may do less with it.
- A new model has little data for its first weeks, so many of its groups are low confidence.
- Self-reported numbers count, at half weight. Some boards publish only vendors' own claims.

## Benchmarks

The tables come from the generator and change when the file is regenerated.

### Per group

1,223 benchmarks from 35 sources. A benchmark tagged for two groups is counted in both rows.

| group | benchmarks | families | benchmarks with the most weight |
|---|---|---|---|
| coding | 328 | 193 | Agent Arena, Text Arena — coding, DII BIRD-Critic, Data Intelligence Index, DesignArena (agentic), Website (frontend, agentic) |
| frontend | 45 | 30 | DesignArena (HTML), Website (HTML), Image to HTML, Video to Website, UI Component, Data Visualization |
| computer | 27 | 11 | CUA-bench Work, DII Workspace-Bench, OSWorld 2.0, CUA-bench Game, Remote Labor Index, OSWorld-Verified |
| browser | 42 | 37 | Search Arena, FutureSearch Deep Research Bench, FACTS Benchmark Suite, FACTS Search, LiveBench Browser, MCPMark Verified (Playwright) |
| tools | 175 | 95 | Finance Agent, Agent Arena, DII BIRD-Interact, OpenRouter tool calls, Cooperation Bench, MCP Atlas |
| research | 64 | 23 | Finance Agent, FutureSearch Deep Research Bench, LiveBench Research, Vals Web Search Index, BrowseComp-Plus, MKA |
| data | 72 | 54 | DII BIRD Mini-Dev, Data Intelligence Index, Data Visualization, Spreadsheet (agentic), LiveBench Data Analysis, LiveBench consecutive events |
| docs | 115 | 53 | Document Arena, Image to HTML, Video to Website, FACTS Multimodal, Humanity's Sixth Sense, VisualToolBench |
| writing | 121 | 64 | Agent Arena steerability, DII Workspace-Bench, ASCII art, Slides, PDF documents (agentic), LiveBench Design |
| facts | 91 | 42 | Agent Arena tool hallucination, Search Arena, Text Arena — expert, SimpleQA Verified, FACTS Benchmark Suite, FACTS Grounding |
| longctx | 27 | 24 | Document Arena, Text Arena — longer query, FACTS Grounding, Context Arena MRCR, Continual Learning Bench, CorpFin |
| reason | 190 | 144 | Chess Puzzles, EBR-bench, FrontierMath (Tiers 1–3, Tier 4, Erdős) |
| work | 413 | 105 | Harvey's Legal Agent Benchmark, HLAB-Vals, Legal Research Bench, Finance Agent, Text Arena — business and finance, LiveBench Long Agentic |
| security | 15 | 11 | CyberBench, CyberGym, ExploitGym, CyberGym-E2E, Artificial Analysis Cyber Index, ExploitBench |
| autonomy | 89 | 71 | Agent Arena, SpireClimb, LiveBench Long Agentic, METR Time Horizon, AI4Sci-Bench, Cooperation Bench |

### Sources

| source | publisher | benchmarks used | groups |
|---|---|---|---|
| [Aider LLM Leaderboards](https://aider.chat/docs/leaderboards/) | Aider | 3 | coding, longctx |
| [ARC Prize leaderboard](https://arcprize.org/leaderboard) | ARC Prize Foundation | 5 | autonomy, reason |
| [Arena leaderboards](https://huggingface.co/datasets/lmarena-ai/leaderboard-dataset) | LMArena | 132 | autonomy, browser, coding, docs, facts, frontend, longctx, reason, tools, work, writing |
| [Artificial Analysis](https://artificialanalysis.ai/leaderboards/models) | Artificial Analysis | 41 | autonomy, coding, data, docs, facts, frontend, longctx, reason, research, tools, work, writing |
| [Berkeley Function Calling Leaderboard](https://gorilla.cs.berkeley.edu/leaderboard.html) | UC Berkeley | 10 | autonomy, browser, facts, longctx, tools, writing |
| [Data and SQL agent boards (DABstep, Spider 2.0, BIRD, DII, SpreadsheetBench)](https://huggingface.co/spaces/adyen/DABstep) | Adyen; XLang Lab; BIRD team; RUC | 24 | coding, computer, data, tools, writing |
| [Deep research benchmarks (DeepResearch Bench, FutureSearch DRB)](https://huggingface.co/spaces/muset-ai/DeepResearch-Bench-Leaderboard) | muset-ai / USTC; FutureSearch | 5 | browser, research, writing |
| [Design Arena](https://intelligence.ai/leaderboard) | Intelligence | 27 | coding, data, docs, frontend, writing |
| [Document parsing benchmarks (OmniDocBench, olmOCR-Bench, ParseBench, PureDocBench)](https://github.com/opendatalab/OmniDocBench) | OpenDataLab; Allen AI; LlamaIndex; CASIA | 5 | docs |
| [Economic-work boards (Mercor APEX, GDPval, TheAgentCompany)](https://www.mercor.com/apex/oss-benchmarks/oss-gdpval-leaderboard/) | Mercor and partners; CMU | 15 | autonomy, browser, coding, data, docs, reason, tools, work, writing |
| [Epoch AI Benchmarking Hub](https://epoch.ai/benchmarks) | Epoch AI | 82 | autonomy, coding, computer, data, docs, facts, frontend, longctx, reason, research, security, tools, work, writing |
| [EQ-Bench](https://eqbench.com) | EQ-Bench | 7 | facts, longctx, reason, writing |
| [FACTS Benchmark Suite](https://www.kaggle.com/benchmarks/google/facts) | Google DeepMind | 5 | browser, docs, facts, longctx |
| [Galileo Agent Leaderboard](https://huggingface.co/spaces/galileo-ai/agent-leaderboard) | Galileo | 15 | autonomy, tools, work |
| [HAL: Holistic Agent Leaderboard](https://hal.cs.princeton.edu/) | Princeton University | 13 | autonomy, browser, coding, data, reason, research, tools |
| [Lech Mazur's benchmarks](https://github.com/lechmazur) | Lech Mazur | 18 | facts, reason, writing |
| [LiveBench](https://livebench.ai/) | LiveBench | 37 | autonomy, browser, coding, data, frontend, reason, research, work, writing |
| [LiveCodeBench](https://livecodebench.github.io/leaderboard.html) | LiveCodeBench team | 3 | coding |
| [Long-context benchmarks (Context Arena, RULER, NoLiMa, Fiction.LiveBench)](https://contextarena.ai/) | Context Arena; NVIDIA; Adobe Research; Fiction.live | 5 | longctx, reason |
| [MCP leaderboards (MCP-Universe, MCPMark, MCP-Bench)](https://mcp-universe.github.io/#results) | Salesforce AI Research; MCPMark; Accenture | 34 | browser, coding, data, tools, work |
| [Mercor APEX](https://www.mercor.com/apex/) | Mercor | 33 | browser, coding, data, docs, facts, longctx, reason, research, work, writing |
| [METR Time Horizons](https://metr.org/time-horizons/) | METR | 4 | autonomy, coding |
| [OpenAI agentic benchmarks (MLE-bench, PaperBench, SWE-Lancer)](https://github.com/openai/mle-bench) | OpenAI | 5 | autonomy, coding, data, research |
| [OpenRouter rankings](https://openrouter.ai/rankings) | OpenRouter | 9 | security, tools, work, writing |
| [OSWorld leaderboards](https://osworld-v1.xlang.ai/#benchmark) | XLANG Lab | 4 | autonomy, computer |
| [Scale Labs leaderboards](https://labs.scale.com/leaderboard) | Scale AI | 47 | autonomy, coding, computer, data, docs, facts, reason, tools, work, writing |
| [Security benchmarks (CyberGym family, Cybench)](https://www.cybergym.io/) | UC Berkeley RDI; Stanford | 6 | coding, security |
| [SkillsBench](https://www.skillsbench.ai/leaderboard) | BenchFlow | 5 | autonomy, coding |
| [Snorkel AI leaderboards](https://snorkel.ai/leaderboard/) | Snorkel AI | 46 | autonomy, coding, computer, data, docs, longctx, reason, tools, work, writing |
| [SWE-bench](https://www.swebench.com/) | SWE-bench team | 6 | coding, docs, frontend |
| [Terminal-Bench](https://www.tbench.ai/leaderboard) | Stanford / Laude Institute | 5 | coding |
| [Vals AI benchmarks](https://www.vals.ai/benchmarks) | Vals AI | 531 | autonomy, browser, coding, computer, data, docs, facts, frontend, longctx, reason, research, security, tools, work, writing |
| [Vectara Hallucination Leaderboard](https://github.com/vectara/hallucination-leaderboard) | Vectara | 2 | facts |
| [WebArena family (WebArena, VisualWebArena, WebChoreArena, BrowserGym, BrowseComp-Plus)](https://webarena.dev/) | CMU; University of Tokyo; ServiceNow; University of Waterloo | 13 | autonomy, browser, docs, longctx, research |
| [τ-bench leaderboard](https://taubench.com/leaderboard) | Sierra | 21 | autonomy, browser, coding, tools, work, writing |

Read but not scored: LLM Stats, Steel Benchmark Hub and Yutori's boards (secondary sources, which
list results run and reported elsewhere), harness overhead comparisons (runtime overhead, not model
quality) and the Vercel AI Gateway leaderboard (usage). Their prices still count.

## Refreshing the file

Scripts outside this repository fetch the boards, map the model names, fit the levels and write the
file. Someone reruns them when a vendor ships a model, and commits the new file. Levels move a little
on every refresh, the bars with them, since the bars are the anchor models' levels.
