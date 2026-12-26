import { companyProjectBoardPath, companyProjectSessionsPath, companyProjectWorkflowRunPath } from 'shared/routes';
import { agentLabel } from 'shared/ui/agentRuntimes';

import { tourSelector } from './waitForTarget';

export type TourVariant = 'a' | 'b';

/** What a step may read: ids the tour picked up on earlier pages, and facts about the member. */
export interface TourContext {
  projectId: number | null;
  runId: number | null;
  /** The card whose run the tour follows. */
  taskId: number | null;
  taskNumber: number | null;
  /** The run's state as the status endpoint last reported it; null before it was asked. */
  runState: string | null;
  runFinished: boolean;
  /** The agent whose refused login the run is paused on; null while it is not. */
  runLoginAgent: string | null;
  hasAgent: boolean;
  firstProjectId: number | null;
  feedbackEnabled: boolean;
}

/** A button in the popover that asks the page to do something (fill a field, move a card). */
export interface TourStepAction {
  label: string;
  /** The window event the page listens for. */
  event: string;
  detail?: unknown;
}

export type TourModalKind = 'welcome' | 'recap';

export interface TourStep {
  id: string;
  /** The story step this highlight belongs to; the progress counts these, not the highlights. */
  chapter: number;
  /** The Inertia component the step is shown on, or `any`. */
  page: string;
  /** A `data-tour` key. Without one (and without `targetSelector`) the step is a centred popover. */
  target?: string;
  /** A CSS selector for a target a single `data-tour` key cannot name (a card in a column). */
  targetSelector?: string | ((ctx: TourContext) => string | null);
  /** How long to wait for the target, when it only shows up after the server has done something. */
  targetWaitMs?: number;
  /** For `click` steps: the `data-tour` key a click must land in, when it is not the target itself. */
  clickTarget?: string;
  /**
   * `click`: the member clicks the highlighted element and the tour follows the page that opens.
   * `appear`: the member works inside the highlighted element until `appears` matches something.
   * `next`: a Next button. `finish`: the last step.
   * `modal`: a dialog of its own (`modal`) instead of a popover.
   * `follow-run`: waits for the run the highlighted card started, then opens it.
   * `run`: waits for the followed run to end, then offers Next.
   */
  advance: 'click' | 'appear' | 'next' | 'finish' | 'modal' | 'follow-run' | 'run';
  modal?: TourModalKind;
  /** For `appear` steps: the CSS selector whose first match moves the tour on. */
  appears?: string;
  title: string;
  body: string | ((ctx: TourContext) => string);
  /** Where the popover sits next to its target. */
  side?: 'top' | 'right' | 'bottom' | 'left';
  align?: 'start' | 'center' | 'end';
  /** Buttons that do the step's action for the member, for keyboard and touch. */
  actions?: TourStepAction[];
  /** The step after this one; the following step in the list when absent. */
  next?: (ctx: TourContext) => string;
  /** A page to visit when the member presses Next. */
  visitOnNext?: (ctx: TourContext) => string | null;
  /** Open the sidebar and its groups first, so a sidebar target is on screen. */
  expandSidebar?: boolean;
  /** Dispatched on window before the step looks for its target (open a menu). */
  enterEvent?: string;
  /** Dispatched on window when the step goes away (close that menu again). */
  leaveEvent?: string;
  /** Ask the server for the run's state before showing the step. */
  needsRunStatus?: boolean;
  /** Click the target before highlighting it (a tab that has to be opened). */
  openTarget?: (ctx: TourContext) => boolean;
  /** Before a run is started: without a connected agent the step points to the agent setup instead. */
  needsAgent?: boolean;
  /** Show how the followed run is doing in the corner while the step is up. */
  watchRun?: boolean;
}

/** Window events the tour sends to the pages it works on. */
export const TOUR_EVENTS = {
  fillTaskTitle: 'product-tour:fill-task-title',
  moveCardToTrigger: 'product-tour:move-card-to-trigger-column',
  openUserMenu: 'product-tour:open-user-menu',
  closeUserMenu: 'product-tour:close-user-menu',
  closeAssetPreview: 'product-tour:close-asset-preview',
  openAssetsTab: 'product-tour:open-assets-tab',
} as const;

export const HELLO_FLOW_CARD = 'template-card:aixle/hello-flow';

/** The step the "first run finished" toast brings the member back to. */
export const RUN_RESULT_STEP = 'a-wait';

const CARD = tourSelector('board-card');
const CARD_IN_TRIGGER_COLUMN = `${tourSelector('board-trigger-column')} ${CARD}`;
// The trigger has a short cooldown and the run is created by the server, so the card's run shows up
// a few seconds after the drop.
export const RUN_APPEARS_MS = 60_000;

const boardPath = (ctx: TourContext) => (ctx.projectId ? companyProjectBoardPath(ctx.projectId) : null);

const TOUR_A: TourStep[] = [
  // Act 1. Get the assistant
  {
    id: 'a-welcome',
    chapter: 1,
    page: 'Projects/IndexPage',
    advance: 'modal',
    modal: 'welcome',
    title: 'Welcome to Flow!',
    body:
      'Here people and AI agents work together on your team’s processes. In the next five minutes you will set ' +
      'up a small assistant: you give it a company name, AI agents research the company and make a one-page ' +
      'profile. Work in Flow lives in projects. You can create one from scratch or start from a template. We ' +
      'suggest a template.',
  },
  {
    id: 'a-templates',
    chapter: 2,
    page: 'Projects/IndexPage',
    target: 'nav-templates',
    advance: 'click',
    expandSidebar: true,
    side: 'right',
    title: 'Templates',
    body: 'A template is a project that someone has already set up for you. Open Templates.',
  },
  {
    id: 'a-hello-flow',
    chapter: 2,
    page: 'Templates/IndexPage',
    target: HELLO_FLOW_CARD,
    advance: 'click',
    side: 'right',
    title: 'Hello Flow',
    body: 'Hello Flow is the assistant from the welcome screen: give it a company, get a one-pager. It needs nothing connected. Open it.',
  },
  {
    id: 'a-inside',
    chapter: 3,
    page: 'Templates/ShowPage',
    target: 'template-parts',
    advance: 'next',
    side: 'left',
    title: 'How the assistant works',
    body:
      'You put a request on the Board: a card with a company name. A Trigger notices the card and starts the ' +
      'Workflow, a recipe with two steps: research the company, then lay out the one-pager. Two Agents do the ' +
      'work, one step each: a researcher and a designer.',
  },
  {
    id: 'a-install-link',
    chapter: 3,
    page: 'Templates/ShowPage',
    target: 'template-install',
    advance: 'click',
    side: 'left',
    title: 'Install it',
    body: 'Install it and you will see each of these in your own project.',
  },
  {
    id: 'a-install',
    chapter: 4,
    page: 'Templates/InstallPage',
    target: 'install-submit',
    advance: 'click',
    side: 'top',
    align: 'end',
    title: 'A project of your own',
    body: 'This creates a new project for you, with the board, agents, workflow and trigger already set up.',
  },
  // Act 2. Make a request
  {
    id: 'a-trigger',
    chapter: 5,
    page: 'Projects/TemplateInstalls/ShowPage',
    target: 'setup-trigger-activate',
    advance: 'click',
    side: 'bottom',
    title: 'Switch the trigger on',
    body:
      'This workflow starts from the board: when a card lands in the Researching column, a trigger launches it. ' +
      'Triggers come switched off after install. Activate this one now so the project works. A card on the board ' +
      'is only one way to start a workflow; we will show the others in a moment.',
  },
  {
    id: 'a-trigger-on',
    chapter: 5,
    page: 'Projects/TemplateInstalls/ShowPage',
    target: 'setup-checklist',
    advance: 'next',
    side: 'left',
    title: 'Ready to go',
    body: 'The trigger is on and Hello Flow needs nothing else. Now let’s see how this workflow actually works.',
    visitOnNext: boardPath,
  },
  {
    id: 'a-board',
    chapter: 6,
    page: 'Projects/Board/BoardPage',
    target: 'board-add-task',
    advance: 'click',
    needsAgent: true,
    side: 'bottom',
    align: 'start',
    title: 'The board',
    body:
      'This is the board. Each card is one request, and the columns show where it is: waiting in To research, ' +
      'being worked on in Researching, finished in Done. Add a card.',
  },
  {
    id: 'a-title',
    chapter: 6,
    page: 'Projects/Board/BoardPage',
    target: 'create-task-form',
    advance: 'appear',
    appears: CARD,
    side: 'left',
    align: 'start',
    actions: [
      {
        label: 'Use dualbootpartners.com',
        event: TOUR_EVENTS.fillTaskTitle,
        detail: { title: 'dualbootpartners.com' },
      },
    ],
    title: 'A company name',
    body: 'Type a company name as the title. Try dualbootpartners.com, then click Create task.',
  },
  {
    id: 'a-send',
    chapter: 7,
    page: 'Projects/Board/BoardPage',
    target: 'board',
    advance: 'appear',
    appears: CARD_IN_TRIGGER_COLUMN,
    needsAgent: true,
    side: 'bottom',
    align: 'center',
    actions: [{ label: 'Move to Researching', event: TOUR_EVENTS.moveCardToTrigger }],
    title: 'Send it to work',
    body:
      'The card is waiting. The lightning icon marks the column with your trigger. Move the card into ' +
      'Researching and the workflow starts.',
  },
  {
    id: 'a-starting',
    chapter: 7,
    page: 'Projects/Board/BoardPage',
    targetSelector: CARD_IN_TRIGGER_COLUMN,
    targetWaitMs: RUN_APPEARS_MS,
    advance: 'follow-run',
    side: 'right',
    title: 'The workflow is starting',
    body: 'The trigger noticed your card. One moment while the run starts…',
  },
  // Act 3. While the agents work
  {
    id: 'a-run',
    chapter: 8,
    page: 'Projects/WorkflowRuns/ShowPage',
    target: 'run-sessions',
    advance: 'next',
    side: 'bottom',
    align: 'start',
    title: 'Your request is being worked on',
    body:
      'This is a run: one pass of the workflow for your card. Each step of the workflow runs as a session, so ' +
      'there are two: the researcher is working now, the designer comes next. It takes about three minutes. ' +
      'Let’s look around the project meanwhile. We will bring you back when the one-pager is ready.',
  },
  ...(
    [
      ['nav-tasks', 'Boards', 'The board where you added your card.'],
      ['nav-workflows', 'Workflows', 'The recipe your agents are following right now: research, then lay out.'],
      [
        'nav-triggers',
        'Triggers',
        'The trigger you switched on starts the workflow when a card enters a column. Other triggers start a ' +
          'workflow on a schedule, from a message to the Flow app in Slack or Microsoft Teams, when a task changes ' +
          'in Jira, Linear or another tracker, when a pull request is reviewed, when an email arrives at an address ' +
          'Flow gives you, from a webhook, or by hand with the Run button.',
      ],
      ['nav-sessions', 'Sessions & Runs', 'Every run, including the one going now, with its full log.'],
      ['nav-assets', 'Assets', 'Files the agents produce. Your one-pager will be saved here.'],
      ['nav-agents', 'Agents', 'Your researcher and designer. Each has its own instructions.'],
    ] as const
  ).map(([target, title, body]): TourStep => ({
    id: `a-${target}`,
    chapter: 9,
    page: 'Projects/WorkflowRuns/ShowPage',
    target,
    advance: 'next',
    expandSidebar: true,
    watchRun: true,
    side: 'right',
    title,
    body,
  })),
  {
    id: 'a-own-tools',
    chapter: 10,
    page: 'Projects/WorkflowRuns/ShowPage',
    target: 'nav-own-tools',
    advance: 'next',
    expandSidebar: true,
    watchRun: true,
    side: 'right',
    title: 'Bring your own tools',
    body:
      'Hello Flow only needs the open web. When your process needs your own tools, this is where they go. ' +
      'Wrappers turn your own script or API into a tool an agent can use. Skills are know-how an agent can load. ' +
      'Connectors are MCP servers with ready-made tools for outside services. Repositories hold your code, for ' +
      'agents to read and change. Trackers link your projects in Jira, Linear or GitHub Projects. Integrations ' +
      'are the accounts Flow connects to for you, such as GitHub, Slack or Jira.',
  },
  {
    id: RUN_RESULT_STEP,
    chapter: 10,
    page: 'Projects/WorkflowRuns/ShowPage',
    target: 'run-sessions',
    advance: 'run',
    side: 'bottom',
    align: 'start',
    title: 'Your one-pager',
    body: (ctx) => {
      if (!ctx.runFinished && ctx.runLoginAgent) {
        return (
          `The run is paused: your ${agentLabel(ctx.runLoginAgent)} login was refused. Sign in again and the ` +
          'agents continue where they stopped.'
        );
      }
      if (!ctx.runFinished) return 'The agents are still at work. We will open the result as soon as they finish.';
      if (ctx.runState === 'completed') return 'Your one-pager is ready.';
      return 'This run did not finish. The card’s comment says why: if its title is not a company name, rename it and move it to Researching again.';
    },
    next: (ctx) => (ctx.runState === 'completed' ? 'a-done-card' : 'a-menu'),
    visitOnNext: (ctx) => (ctx.runState === 'completed' ? boardPath(ctx) : null),
  },
  // Act 4. The result
  {
    id: 'a-done-card',
    chapter: 11,
    page: 'Projects/Board/BoardPage',
    targetSelector: (ctx) => (ctx.taskId ? `${CARD}[data-task-id="${ctx.taskId}"]` : null),
    advance: 'next',
    side: 'left',
    title: 'Done by itself',
    body: 'Your card moved to Done by itself: the agents finished.',
    visitOnNext: (ctx) => {
      const board = boardPath(ctx);
      return board && ctx.taskNumber ? `${board}?n=${ctx.taskNumber}` : board;
    },
  },
  {
    id: 'a-assets-tab',
    chapter: 11,
    page: 'Projects/Board/BoardPage',
    target: 'task-assets-tab',
    // Next on the previous step reloads the board with the card's drawer: the tab shows up only after that.
    targetWaitMs: 20_000,
    advance: 'click',
    side: 'bottom',
    title: 'Your one-pager',
    body:
      'The researcher found sources about the company, the designer turned them into a one-pager. It is attached ' +
      'to the card and saved in Assets. Open the Assets tab.',
  },
  {
    id: 'a-picture',
    chapter: 11,
    page: 'Projects/Board/BoardPage',
    target: 'task-asset-image',
    enterEvent: TOUR_EVENTS.openAssetsTab,
    advance: 'click',
    side: 'left',
    title: 'Open the picture',
    body: 'Open the one-pager’s picture.',
  },
  {
    id: 'a-preview',
    chapter: 11,
    page: 'Projects/Board/BoardPage',
    target: 'asset-preview',
    advance: 'next',
    side: 'left',
    align: 'start',
    leaveEvent: TOUR_EVENTS.closeAssetPreview,
    title: 'Here it is',
    body: 'Facts with dates, and a link to every source. The .html next to it is the same page with working links, to download.',
  },
  {
    id: 'a-menu',
    chapter: 12,
    page: 'any',
    target: 'user-menu',
    advance: 'next',
    expandSidebar: true,
    enterEvent: TOUR_EVENTS.openUserMenu,
    leaveEvent: TOUR_EVENTS.closeUserMenu,
    side: 'right',
    align: 'end',
    title: 'Your menu',
    body: (ctx) =>
      'Start this tour again from here any time.' +
      (ctx.feedbackEnabled ? ' Here you can also send us feedback: a bug, an idea or a question.' : '') +
      ' My Profile is where you set up Personal MCP, more on that in a second.',
  },
  {
    id: 'a-recap',
    chapter: 13,
    page: 'any',
    advance: 'modal',
    modal: 'recap',
    title: 'That was the whole loop',
    body:
      'You put a request on a board, a trigger started a workflow, two agents did the work one step each, and ' +
      'the result came back to the card. Your own process works the same way. What next?',
  },
];

const TOUR_B: TourStep[] = [
  {
    id: 'b1',
    chapter: 1,
    page: 'Projects/IndexPage',
    target: 'projects-list',
    advance: 'next',
    title: 'Projects',
    body: 'Work in Flow lives in projects. Each has its own board, workflows and agents.',
    next: (ctx) => (ctx.firstProjectId ? 'b2' : 'b4'),
    visitOnNext: (ctx) => (ctx.firstProjectId ? companyProjectBoardPath(ctx.firstProjectId) : null),
  },
  {
    id: 'b2',
    chapter: 2,
    page: 'Projects/Board/BoardPage',
    target: 'board',
    advance: 'next',
    title: 'Tasks',
    body: 'Each card on the board is one request. Moving a card into a column with a trigger starts a workflow.',
    visitOnNext: (ctx) => (ctx.firstProjectId ? companyProjectSessionsPath(ctx.firstProjectId) : null),
  },
  {
    id: 'b3',
    chapter: 3,
    page: 'Projects/Sessions/SessionsRunsPage',
    target: 'sessions-list',
    advance: 'next',
    title: 'Sessions & Runs',
    body: 'A run is one pass of a workflow; each of its steps runs as a session. Every run and session of the project is listed here, live.',
  },
  {
    id: 'b4',
    chapter: 4,
    page: 'any',
    advance: 'finish',
    title: 'That’s Flow',
    body: 'You can follow everything here. Ask an admin to give you edit access to run workflows.',
  },
];

export const TOURS: Record<TourVariant, TourStep[]> = { a: TOUR_A, b: TOUR_B };

export function firstStepId(variant: TourVariant): string {
  return TOURS[variant][0].id;
}

export function findStep(variant: TourVariant, stepId: string): TourStep | undefined {
  return TOURS[variant].find((step) => step.id === stepId);
}

/** The step after `step`, or null at the end of the tour. */
export function nextStepId(variant: TourVariant, step: TourStep, ctx: TourContext): string | null {
  if (step.next) return step.next(ctx);
  const steps = TOURS[variant];
  const index = steps.indexOf(step);
  return steps[index + 1]?.id ?? null;
}

export function stepBody(step: TourStep, ctx: TourContext): string {
  return typeof step.body === 'function' ? step.body(ctx) : step.body;
}

export function stepTargetSelector(step: TourStep, ctx: TourContext): string | null {
  if (typeof step.targetSelector === 'function') return step.targetSelector(ctx);
  return step.targetSelector ?? (step.target ? tourSelector(step.target) : null);
}

/** Where `stepId` sits in its tour, by story step, counted from 1. */
export function stepPosition(variant: TourVariant, stepId: string): { step: number; total: number } {
  const steps = TOURS[variant];
  return { step: findStep(variant, stepId)?.chapter ?? 1, total: steps[steps.length - 1].chapter };
}

/** The run page of the followed run. */
export const runPath = (ctx: Pick<TourContext, 'projectId' | 'runId'>) =>
  ctx.projectId && ctx.runId ? companyProjectWorkflowRunPath(ctx.projectId, ctx.runId) : null;
