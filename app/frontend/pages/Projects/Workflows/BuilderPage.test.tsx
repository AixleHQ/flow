import '@testing-library/jest-dom/vitest';
import { acceptCompletion, currentCompletions, setSelectedCompletion, startCompletion } from '@codemirror/autocomplete';
import { EditorView } from '@codemirror/view';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { buildAssetPicker } from 'test/factories/assetPicker';
import { buildAwsOidcRolePicker } from 'test/factories/awsOidc';
import { buildAzureRolePicker } from 'test/factories/azure';
import { buildGoogleRolePicker } from 'test/factories/google';
import { buildIntegrationPicker } from 'test/factories/integrationPicker';
import { buildRunnerSummary } from 'test/factories/runner';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { visitHeld } from 'test/inertiaVisit';
import { act, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import type { aggregatePayload } from './builderDraft';
import BuilderPage from './BuilderPage';

// --- Inline fixtures (structurally match the page's Props/Step/Workflow shapes) ---

const makeStep = (overrides: Record<string, unknown> = {}) => ({
  id: 1,
  name: 'Draft spec',
  instructions: null,
  position: 1,
  agentId: null,
  requiredAgentRuntime: null,
  preferredModel: null,
  reasoningEffort: null,
  runnerId: null,
  interface: null,
  allowNonInteractive: false,
  skipPolicy: 'never',
  onFailure: 'fail',
  maxRetries: 0,
  bmadEnabled: false,
  dependsOnStepIds: [] as number[],
  toolIds: [] as number[],
  mcpServerIds: [] as number[],
  mcpToolLimits: {} as Record<string, string[]>,
  skillIds: [] as number[],
  assetIds: [] as number[],
  repositoryIds: [] as number[],
  configItemIds: [] as number[],
  inputAssetSpecs: [] as { name: string; assetType: string; required: boolean; namePattern?: string | null }[],
  outputAssetSpecs: [] as { name: string; assetType: string; required: boolean; namePattern?: string | null }[],
  subSteps: [] as {
    id: number;
    name: string;
    instructions: string | null;
    position: number;
    required: boolean;
  }[],
  ...overrides,
});

const makeWorkflow = (overrides: Record<string, unknown> = {}) => ({
  id: 3,
  name: 'Release pipeline',
  description: null,
  scopeType: 'project',
  scopeIndicator: 'Project',
  currentVersionNumber: 1,
  inheritAllProjectResources: false,
  baseToolIds: [] as number[],
  baseSkillIds: [] as number[],
  baseMCPServerIds: [] as number[],
  baseMCPToolLimits: {} as Record<string, string[]>,
  baseAssetIds: [] as number[],
  baseRepositoryIds: [] as number[],
  baseConfigItemIds: [] as number[],
  ...overrides,
});

const projectProps = (overrides: Record<string, unknown> = {}) => ({
  project: { id: 7, name: 'Apollo' },
  workflow: makeWorkflow(),
  steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 }), makeStep({ id: 2, name: 'Implement', position: 2 })],
  agents: [],
  tools: [],
  toolGroups: [],
  skills: [],
  mcpServers: [],
  assets: [],
  repositories: [],
  configItems: [],
  agentModels: [],
  readOnly: false,
  configuredAgents: [] as string[],
  // The saved workflow's data-flow issues; with them the page does not ask for a check on load.
  issues: [] as unknown[],
  ...overrides,
});

// --- Save: PUT …/aggregate, answered with the saved state the way the server echoes it ---

const SAVE_ROUTE = 'PUT /api/v1/projects/7/workflows/3/aggregate';
const CHECK_ROUTE = 'POST /api/v1/projects/7/workflows/3/aggregate/check';

type Aggregate = ReturnType<typeof aggregatePayload>;
interface SaveBody {
  baseVersion: number;
  aggregate: Aggregate;
}

const CONFIG_FIELDS: Record<string, string> = {
  inherit_all_project_resources: 'inheritAllProjectResources',
  base_tool_ids: 'baseToolIds',
  base_skill_ids: 'baseSkillIds',
  base_mcp_server_ids: 'baseMCPServerIds',
  base_asset_ids: 'baseAssetIds',
  base_repository_ids: 'baseRepositoryIds',
  base_config_item_ids: 'baseConfigItemIds',
  base_aws_oidc_role_ids: 'baseAwsOidcRoleIds',
  base_google_role_ids: 'baseGoogleRoleIds',
  base_azure_role_ids: 'baseAzureRoleIds',
  base_integration_ids: 'baseIntegrationIds',
  base_tracker_ids: 'baseTrackerIds',
  base_mcp_tool_limits: 'baseMCPToolLimits',
};

function savedState({ aggregate }: SaveBody, workflow: ReturnType<typeof makeWorkflow>) {
  const idByKey = new Map(aggregate.steps.map((step, i) => [step.key, step.id ?? 100 + i]));
  const steps = aggregate.steps.map(({ key, dependsOnStepIds, subSteps, ...fields }, i) =>
    makeStep({
      ...fields,
      id: idByKey.get(key),
      position: i + 1,
      dependsOnStepIds: dependsOnStepIds.map((depKey) => idByKey.get(depKey)),
      subSteps: subSteps.map((sub, j) => ({ ...sub, id: sub.id ?? 1000 + 10 * i + j, position: j + 1 })),
    }),
  );
  const config = Object.fromEntries(
    Object.entries(aggregate.config).map(([key, value]) => [CONFIG_FIELDS[key], value]),
  );
  return {
    workflow: {
      ...workflow,
      name: aggregate.name,
      description: aggregate.description,
      runnerId: aggregate.runnerId,
      ...config,
      currentVersionNumber: 2,
    },
    steps,
    currentVersionNumber: 2,
    versionCreated: true,
    issues: [],
  };
}

/**
 * Answers the Save request, recording each body it was sent, and the data-flow check an edit to
 * instructions, dependencies, assets or specs sends a moment later.
 */
function answerSave(workflow = makeWorkflow(), issues: unknown[] = []) {
  const bodies: SaveBody[] = [];
  const checks: { aggregate: Aggregate }[] = [];
  const fetchSpy = answerFetch({
    [SAVE_ROUTE]: (init?: RequestInit) => {
      const body = JSON.parse(String(init?.body)) as SaveBody;
      bodies.push(body);
      return savedState(body, workflow);
    },
    [CHECK_ROUTE]: (init?: RequestInit) => {
      checks.push(JSON.parse(String(init?.body)) as { aggregate: Aggregate });
      return { issues };
    },
  });
  return { fetchSpy, bodies, checks };
}

/** Clicks Save and returns the aggregate it sent. */
async function save(bodies: SaveBody[]): Promise<Aggregate> {
  await userEvent.click(screen.getByRole('button', { name: 'Save' }));
  await waitFor(() => expect(bodies).toHaveLength(1));
  return bodies[0].aggregate;
}

// An edit to the data flow asks for a check a moment later; tests that answer other requests
// replace this with answerSave() or their own answerFetch().
beforeEach(() => {
  answerFetch({ [CHECK_ROUTE]: { issues: [] } });
});

afterEach(() => {
  vi.restoreAllMocks();
  notifications.clean();
});

// Model options as the server sends them, each with the levels its runtime takes for it.
const KIRO_MODELS = [
  {
    agentType: 'kiro_cli',
    models: [
      {
        modelId: 'claude-opus-5.5',
        displayName: 'Opus 5.5',
        reasoningEffortLevels: ['low', 'medium', 'high', 'xhigh', 'max'],
      },
      {
        modelId: 'claude-sonnet-4.6',
        displayName: 'Sonnet 4.6',
        reasoningEffortLevels: ['low', 'medium', 'high', 'max'],
      },
    ],
  },
];

describe('Projects/Workflows/BuilderPage', () => {
  it('renders the sessions sidebar and the first session selected in the detail panel', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Sessions tab is active.
    expect(screen.getByRole('button', { name: 'Sessions' })).toBeInTheDocument();

    // Both sessions listed in the sidebar.
    expect(screen.getAllByText('Draft spec').length).toBeGreaterThan(0);
    expect(screen.getByText('Implement')).toBeInTheDocument();

    // First session is auto-selected: its Name field is populated in the detail panel.
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();

    // Run button is present because a project is set.
    expect(screen.getByRole('button', { name: 'Run' })).toBeInTheDocument();
  });

  it('shows the empty state when there are no sessions', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    expect(screen.getByText('No sessions yet')).toBeInTheDocument();
  });

  it('selecting a different step swaps the detail panel to that step', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Initially the first step's name is the editable Name input value.
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();
    expect(screen.queryByDisplayValue('Implement')).not.toBeInTheDocument();

    // Click the second step card in the sidebar.
    await userEvent.click(screen.getByText('Implement'));

    expect(screen.getByDisplayValue('Implement')).toBeInTheDocument();
  });

  it('asks before leaving over unsaved edits, and saves on Save before going', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });
    expect(visitHeld('/company/projects/7/workflows')).toBe(false);

    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.type(screen.getByPlaceholderText('Session name…'), 'My session{Enter}');
    expect(visitHeld('/company/projects/7/workflows')).toBe(true);

    const question = await screen.findByRole('dialog', { name: 'Save your changes?' });
    await userEvent.click(within(question).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(bodies).toHaveLength(1));
    await waitFor(() =>
      expect(router.visit).toHaveBeenCalledWith(
        new URL('/company/projects/7/workflows', window.location.origin).href,
        expect.anything(),
      ),
    );
  });

  it('a session added from the ghost row is sent on Save as a new step and shows under its saved name', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    // The "Add a session…" ghost row is a div, not a button — click it to start.
    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.type(screen.getByPlaceholderText('Session name…'), 'My session{Enter}');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps).toHaveLength(1);
    expect(aggregate.steps[0]).toMatchObject({ id: null, name: 'My session' });
    expect(aggregate.steps[0].key).toMatch(/^new/);
    expect(await screen.findByDisplayValue('My session')).toBeInTheDocument();
    expect(screen.getByText('My session')).toBeInTheDocument();
  });

  it('a new session that an existing session depends on is sent with the dependency as the new step key', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    // The ghost row focuses its input; the detail panel holds a second "Session name…" field.
    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.keyboard('Research{Enter}');

    // Back on the existing session, make it wait for the new one.
    await userEvent.click(screen.getByText('Draft spec'));
    await userEvent.click(screen.getByPlaceholderText('Select sessions this session depends on…'));
    await userEvent.click(await screen.findByRole('option', { name: '2. Research' }));

    const aggregate = await save(bodies);

    const [existing, added] = aggregate.steps;
    expect(added).toMatchObject({ id: null, name: 'Research' });
    expect(existing).toMatchObject({ id: 1, dependsOnStepIds: [added.key] });
    expect(await screen.findByText(/↳ AFTER\s*Research/)).toBeInTheDocument();
  });

  it('renders a read-only company workflow without editing affordances', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        project: null,
        readOnly: true,
        workflow: makeWorkflow({ name: 'Company onboarding', scopeIndicator: 'Company' }),
      }),
    });

    // Company-level read-only banner.
    expect(
      screen.getByText('This is a company-level workflow. Copy it to your project to customize.'),
    ).toBeInTheDocument();

    // Name renders as static text (not an editable input) and there is no Run affordance (no project).
    expect(screen.getByRole('heading', { level: 1, name: 'Company onboarding' })).toBeInTheDocument();
    expect(screen.queryByDisplayValue('Company onboarding')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Run' })).not.toBeInTheDocument();
  });

  it('renders status badges (AUTO / BMAD / runtime) for a session in the sidebar', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            allowNonInteractive: true,
            bmadEnabled: true,
            requiredAgentRuntime: 'claude_code',
          }),
        ],
      }),
    });

    expect(screen.getByText('AUTO')).toBeInTheDocument();
    expect(screen.getByText('BMAD')).toBeInTheDocument();
    // Runtime value is mapped to its human label (badge + the detail-panel Select option both show it).
    expect(screen.getAllByText('Claude Code').length).toBeGreaterThan(0);
  });

  it('the BMAD "Learn more" link points to the BMAD docs and opens in a new tab', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, bmadEnabled: false })] }),
    });

    const link = screen.getByRole('link', { name: /Learn more/ });
    expect(link).toHaveAttribute('href', 'https://docs.bmad-method.org/');
    expect(link).toHaveAttribute('target', '_blank');
    expect(link).toHaveAttribute('rel', 'noopener noreferrer');

    // Toggling the BMAD Method switch must not change the link.
    // The BMAD switch lives in the same row (togRow) as the "BMAD Method" label.
    const bmadLabel = screen.getByText('BMAD Method');
    const bmadRow = bmadLabel.parentElement?.parentElement as HTMLElement;
    const bmadSwitch = within(bmadRow).getByRole('switch');
    await userEvent.click(bmadSwitch);

    const linkAfter = screen.getByRole('link', { name: /Learn more/ });
    expect(linkAfter).toHaveAttribute('href', 'https://docs.bmad-method.org/');
    expect(linkAfter).toHaveAttribute('target', '_blank');
    expect(linkAfter).toHaveAttribute('rel', 'noopener noreferrer');
  });

  it('marks a session with no dependencies as "ROOT" and a dependent session with an "↳ AFTER" badge', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1, dependsOnStepIds: [] }),
          makeStep({ id: 2, name: 'Implement', position: 2, dependsOnStepIds: [1] }),
        ],
      }),
    });

    // Session 1 (root) gets a ROOT badge; session 2 references its dependency by name.
    expect(screen.getByText('ROOT')).toBeInTheDocument();
    expect(screen.getByText(/↳ AFTER\s*Draft spec/)).toBeInTheDocument();
  });

  it('shows the assigned agent name under a step card in the sidebar', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        agents: [{ id: 42, name: 'Builder Bot' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, agentId: 42 })],
      }),
    });

    // Sidebar card sub-label + the Agent <Select> option both surface the name.
    expect(screen.getAllByText('Builder Bot').length).toBeGreaterThan(0);
  });

  it('removing a session through the modal drops it, and the dependencies on it, from the Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1 }),
          makeStep({ id: 2, name: 'Implement', position: 2, dependsOnStepIds: [1] }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Delete session "Draft spec"' }));
    expect(await screen.findByRole('dialog', { name: 'Remove Session' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Remove' }));

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Remove Session' })).not.toBeInTheDocument());
    expect(screen.queryByText('Draft spec')).not.toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps).toHaveLength(1);
    expect(aggregate.steps[0]).toMatchObject({ id: 2, name: 'Implement', dependsOnStepIds: [] });
  });

  it('cancelling the remove-session modal closes it and keeps the session', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Delete session "Draft spec"' }));
    expect(await screen.findByRole('dialog', { name: 'Remove Session' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Cancel' }));

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Remove Session' })).not.toBeInTheDocument());
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it('a config item attached to a step is sent in its configItemIds on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        configItems: [
          { id: 11, name: 'STRIPE_KEY', itemType: 'secret' },
          { id: 12, name: 'API_BASE', itemType: 'variable' },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: /secrets and variables/i }));
    await userEvent.click(await screen.findByText('STRIPE_KEY (secret)'));
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].configItemIds).toEqual([11]);
  });

  it('offers cloud roles on a session only when the project has some, and sends each picked one in its own list on Save', async () => {
    const { unmount } = renderAuthedPage(<BuilderPage />, { props: projectProps() });
    expect(screen.getByRole('combobox', { name: /secrets and variables/i })).toBeInTheDocument();
    expect(screen.queryByRole('combobox', { name: 'Cloud roles' })).not.toBeInTheDocument();
    unmount();

    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        awsOidcRoles: [buildAwsOidcRolePicker({ id: 31, name: 'prod-diagnose' })],
        googleRoles: [buildGoogleRolePicker({ id: 51, name: 'reports' })],
        azureRoles: [buildAzureRolePicker({ id: 71, name: 'ops' })],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Cloud roles' }));
    expect(await screen.findByText('Google Cloud')).toBeInTheDocument();
    expect(screen.getByText('Azure')).toBeInTheDocument();
    await userEvent.click(await screen.findByRole('option', { name: 'prod-diagnose (123456789012)' }));
    await userEvent.click(screen.getByRole('combobox', { name: 'Cloud roles' }));
    await userEvent.click(
      await screen.findByRole('option', { name: 'reports (reports-agent@acme-flow.iam.gserviceaccount.com)' }),
    );
    await userEvent.click(screen.getByRole('combobox', { name: 'Cloud roles' }));
    await userEvent.click(await screen.findByRole('option', { name: 'ops (6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f)' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].awsOidcRoleIds).toEqual([31]);
    expect(aggregate.steps[0].googleRoleIds).toEqual([51]);
    expect(aggregate.steps[0].azureRoleIds).toEqual([71]);
  });

  it('offers integrations on a session only when the project has some, and sends the picked one on Save', async () => {
    const { unmount } = renderAuthedPage(<BuilderPage />, { props: projectProps() });
    expect(screen.queryByRole('combobox', { name: 'Integrations' })).not.toBeInTheDocument();
    unmount();

    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        integrations: [buildIntegrationPicker({ id: 41, name: 'Coder (alice)' })],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Integrations' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Coder (alice) (coder @ coder.example.com)' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].integrationIds).toEqual([41]);
  });

  it('offers trackers on a session only when the project has an attached one, and sends the picked one on Save', async () => {
    const { unmount } = renderAuthedPage(<BuilderPage />, { props: projectProps() });
    expect(screen.queryByRole('combobox', { name: 'Trackers' })).not.toBeInTheDocument();
    unmount();

    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        trackers: [
          { id: 51, handle: 'boards', name: 'Customer Platform', provider: 'azure_devops', primary: true },
          { id: 52, handle: 'old', name: 'Old', provider: 'jira', status: 'detached' },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Trackers' }));
    expect(screen.queryByRole('option', { name: /Old/ })).not.toBeInTheDocument();
    await userEvent.click(
      await screen.findByRole('option', { name: 'Customer Platform (boards, azure_devops, primary)' }),
    );
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].trackerIds).toEqual([51]);
  });

  // "Inherit all" never attaches a tracker, so its picker stays usable while it is on.
  it('a base tracker is sent in base_tracker_ids on Save, with "inherit all" on', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: true });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow,
        trackers: [
          { id: 51, handle: 'boards', name: 'Customer Platform', provider: 'azure_devops', access: 'read_only' },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('combobox', { name: 'Trackers' }));
    await userEvent.click(
      await screen.findByRole('option', { name: 'Customer Platform (boards, azure_devops, read-only)' }),
    );
    const aggregate = await save(bodies);

    expect(aggregate.config.base_tracker_ids).toEqual([51]);
  });

  it('renders drag handles for sessions in the tree nav', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Both sessions have drag handles in the tree nav.
    const dragHandles = screen.getAllByTitle(/Drag to reorder session/);
    expect(dragHandles.length).toBe(2);
  });

  it('renders the session tree nav with both sessions', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Both session names appear in the tree nav.
    expect(screen.getAllByText('Draft spec').length).toBeGreaterThan(0);
    expect(screen.getByText('Implement')).toBeInTheDocument();
  });

  it('opening the Run drawer shows it titled for the workflow', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Do the thing' })],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Run' }));

    const drawer = await screen.findByRole('dialog');
    expect(drawer.textContent).toMatch(/Run:.*Release pipeline/);
    expect(screen.getByText('Execution mode')).toBeInTheDocument();
  });

  it('disables the Run button when no session has instructions', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Default makeStep has no instructions, so Run should be disabled.
    expect(screen.getByRole('button', { name: 'Run' })).toBeDisabled();
  });

  it('an edited session name is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ id: 1, key: '1', name: 'Draft spec!' });
  });

  it('an edit shows the unsaved-changes notice until Save succeeds, then reports the new version', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Do the thing' })],
      }),
    });

    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(screen.queryByText('Unsaved changes — press Save to keep them')).not.toBeInTheDocument();

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');

    expect(screen.getByText('Unsaved changes — press Save to keep them')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
    // A run uses the saved workflow, so it waits for the save.
    expect(screen.getByRole('button', { name: 'Run' })).toBeDisabled();

    const aggregate = await save(bodies);

    expect(bodies[0].baseVersion).toBe(1);
    expect(aggregate.steps[0].name).toBe('Draft spec!');
    expect(await screen.findByText('Saved as version 2')).toBeInTheDocument();
    expect(screen.queryByText('Unsaved changes — press Save to keep them')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Run' })).toBeEnabled();
  });

  it('Save puts the saved workflow in the page kept in history, so Back does not bring the old one', async () => {
    const { bodies } = answerSave();
    const props = projectProps();
    renderAuthedPage(<BuilderPage />, { props });

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');
    await save(bodies);
    expect(await screen.findByText('Saved as version 2')).toBeInTheDocument();

    const visit = vi.mocked(router.replace).mock.lastCall?.[0];
    expect(visit).toMatchObject({ preserveState: true, preserveScroll: true });
    const propsAfterSave = visit?.props as unknown as (current: Record<string, unknown>) => Record<string, unknown>;
    expect(propsAfterSave(props)).toMatchObject({
      project: props.project,
      workflow: { id: 3, currentVersionNumber: 2 },
      steps: [{ name: 'Draft spec!' }, { name: 'Implement' }],
    });

    const anotherPage = { project: props.project, tasks: [] };
    expect(propsAfterSave(anotherPage)).toBe(anotherPage);
  });

  it('a Save refused with a conflict keeps the edit on screen and says how to recover it', async () => {
    answerFetch({
      [SAVE_ROUTE]: new Response(
        JSON.stringify({
          code: 'stale_version',
          message: 'Someone else saved a newer version (v2). Reload to see their changes before saving.',
          details: { currentVersionNumber: 2 },
        }),
        { status: 409, headers: { 'Content-Type': 'application/json' } },
      ),
    });
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(
      await screen.findByText(
        'Someone else saved a newer version (v2). Reload to see their changes before saving. Your edits are still here — copy what you need, then reload.',
      ),
    ).toBeInTheDocument();
    expect(screen.getByDisplayValue('Draft spec!')).toBeInTheDocument();
    expect(screen.getByText('Unsaved changes — press Save to keep them')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
  });

  it('the chosen agent is sent in the step agentId on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        agents: [{ id: 42, name: 'Builder Bot' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, agentId: null })],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Agent' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Builder Bot' }));
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].agentId).toBe(42);
  });

  it('shows the On Failure select in the Behavior section', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, onFailure: 'retry' })],
      }),
    });

    // On Failure select is visible in the Behavior section.
    expect(screen.getByText('Behavior')).toBeInTheDocument();
  });

  it('shows the On Failure select defaulting to Fail', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, onFailure: 'fail' })] }),
    });

    // Behavior section is always visible.
    expect(screen.getByText('Behavior')).toBeInTheDocument();
  });

  it('adds an asset spec row when "+ Add input" is clicked in the Data Flow section', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    // The Data Flow section is always visible; "None added" is shown by default.
    expect(screen.getAllByText('None added').length).toBeGreaterThan(0);

    // Click the "+ Add input" button to add an input spec.
    await userEvent.click(screen.getByRole('button', { name: '+ Add input' }));

    // A new editable path input (with the placeholder) appears.
    expect(await screen.findByPlaceholderText('e.g. report.md')).toBeInTheDocument();
  });

  it('renders sub-steps nested under a session in the tree nav', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            subSteps: [
              { id: 11, name: 'Task Alpha', instructions: null, position: 1, required: true },
              { id: 12, name: 'Task Beta', instructions: null, position: 2, required: false },
            ],
          }),
        ],
      }),
    });

    // Both sub-step names appear in the tree nav.
    expect(screen.getByText('Task Alpha')).toBeInTheDocument();
    expect(screen.getByText('Task Beta')).toBeInTheDocument();
  });

  it('shows the no-dependency helper text in the Dependencies section for a root session', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, dependsOnStepIds: [] })] }),
    });

    expect(
      screen.getByText('No dependencies — this session can run in parallel with other root sessions.'),
    ).toBeInTheDocument();
  });

  it('offers a tool group as a section whose members open individually', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [
          { id: 10, name: 'Board List Tasks' },
          { id: 11, name: 'Board Move Task' },
          { id: 20, name: 'Echo Greeter' },
        ],
        toolGroups: [{ tag: 'board', label: 'Board management', toolIds: [10, 11] }],
        workflow: makeWorkflow({ inheritAllProjectResources: false }),
      }),
    });

    // Open the session-level Tools picker (first "None added" field in the Resources section).
    await userEvent.click(screen.getAllByPlaceholderText('None added')[0]);

    // The group shows as a section header; its members stay folded away until asked for.
    expect(await screen.findByRole('checkbox', { name: /Board management/ })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Board List Tasks' })).not.toBeInTheDocument();
    // Ungrouped custom tool stays individual.
    expect(screen.getByRole('option', { name: 'Echo Greeter' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Expand Board management' }));

    expect(screen.getByRole('option', { name: 'Board List Tasks' })).toBeInTheDocument();
    expect(screen.getByRole('option', { name: 'Board Move Task' })).toBeInTheDocument();
  });

  it('renders the workflow scope indicator badge in the header', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ workflow: makeWorkflow({ scopeIndicator: 'Project' }) }),
    });

    // The scope indicator is shown as a badge next to the title.
    expect(screen.getByText('Project')).toBeInTheDocument();
  });

  it('opening the Triggers tab reveals the triggers content', async () => {
    answerFetch({ 'GET /api/v1/projects/7/workflows/:workflow/triggers': { triggers: [] } });
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Tab is not active initially — triggers content not visible.
    expect(screen.queryByText(/how this workflow launches/)).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Triggers' }));

    // The TriggersTab heading appears (text is split across elements).
    expect(await screen.findByText('Triggers', { selector: 'div' })).toBeInTheDocument();
    expect(await screen.findByText(/how this workflow launches/)).toBeInTheDocument();
  });

  it('opens the Runs tab the address names, and puts the chosen tab in the address', async () => {
    answerFetch({
      'GET /api/v1/projects/7/workflows/3/runs': { entries: [], total: 0, next_page: null },
    });
    window.history.replaceState(null, '', '/company/projects/7/workflows/3/builder?tab=runs');
    try {
      renderAuthedPage(<BuilderPage />, { props: projectProps() });
      expect(await screen.findByText('This workflow has not run yet.')).toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: 'Base Resources' }));
      expect(router.replace).toHaveBeenLastCalledWith(
        expect.objectContaining({ url: '/company/projects/7/workflows/3/builder?tab=base-resources' }),
      );

      await userEvent.click(screen.getByRole('button', { name: 'Sessions' }));
      expect(router.replace).toHaveBeenLastCalledWith(
        expect.objectContaining({ url: '/company/projects/7/workflows/3/builder', preserveState: true }),
      );
    } finally {
      window.history.replaceState(null, '', '/');
    }
  });

  it('offers an email trigger on the Triggers tab once the deployment receives email, replying as the project', async () => {
    answerFetch({ 'GET /api/v1/projects/7/workflows/:workflow/triggers': { triggers: [] } });
    renderAuthedPage(<BuilderPage />, { props: projectProps({ emailTriggersAvailable: true }) });

    await userEvent.click(screen.getByRole('button', { name: 'Triggers' }));
    await userEvent.click(await screen.findByText("When an email arrives at the trigger's address"));

    expect(await screen.findByRole('textbox', { name: 'Sender name for replies' })).toHaveAttribute(
      'placeholder',
      'Apollo',
    );
  });

  it('an edited workflow name is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.type(screen.getByRole('textbox', { name: 'Workflow name' }), '!');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.name).toBe('Release pipeline!');
    expect(await screen.findByDisplayValue('Release pipeline!')).toBeInTheDocument();
  });

  it('an edited workflow description is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.type(screen.getByPlaceholderText('Add a description…'), 'Ship');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.description).toBe('Ship');
  });

  it('toggling "Inherit all project resources" shows the helper text and is sent in the config on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, { props: projectProps({ workflow }) });

    // Navigate to the Base Resources tab, then flip the inherit switch.
    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('switch'));

    expect(
      await screen.findByText(/Tools, skills, MCP servers, and assets from the project level are included/),
    ).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.config.inherit_all_project_resources).toBe(true);
  });

  it('attaching a base tool group from its header sends every member in base_tool_ids on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [
          { id: 10, name: 'Board List Tasks' },
          { id: 11, name: 'Board Move Task' },
        ],
        toolGroups: [{ tag: 'board', label: 'Board management', toolIds: [10, 11] }],
        workflow,
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByPlaceholderText('Select tools…'));
    await userEvent.click(await screen.findByRole('checkbox', { name: /Board management/ }));

    const aggregate = await save(bodies);

    // One click on the header attaches the whole family.
    expect(aggregate.config.base_tool_ids).toEqual([10, 11]);
  });

  it('attaching one tool out of a base group sends that id alone in base_tool_ids on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [
          { id: 10, name: 'Board List Tasks' },
          { id: 11, name: 'Board Move Task' },
        ],
        toolGroups: [{ tag: 'board', label: 'Board management', toolIds: [10, 11] }],
        workflow,
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByPlaceholderText('Select tools…'));
    await userEvent.click(await screen.findByRole('button', { name: 'Expand Board management' }));
    await userEvent.click(screen.getByRole('option', { name: 'Board Move Task' }));

    const aggregate = await save(bodies);

    // A subset stays a subset — no silent expansion to the whole group.
    expect(aggregate.config.base_tool_ids).toEqual([11]);
  });

  it('a runner picked under Base Resources is sent as runnerId on Save', async () => {
    const workflow = makeWorkflow();
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow,
        runners: [buildRunnerSummary({ id: 4, name: 'Prod VPC' })],
        features: { externalRunners: true },
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    expect(screen.getByRole('combobox', { name: 'Runner' })).toHaveDisplayValue('Hosted (default)');
    await userEvent.click(screen.getByRole('combobox', { name: 'Runner' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Prod VPC · Connected' }));

    const aggregate = await save(bodies);

    expect(aggregate.runnerId).toBe(4);
  });

  it('warns about a runner that is deleted, disabled or revoked, and keeps it selected', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow: makeWorkflow({ runnerId: 4 }),
        runners: [buildRunnerSummary({ id: 4, name: 'Old box', deleted: true })],
        features: { externalRunners: true },
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(screen.getByRole('combobox', { name: 'Runner' })).toHaveDisplayValue('Old box · Deleted');
    expect(screen.getByText(/Runner "Old box" is deleted\. Runs of this workflow fail/)).toBeInTheDocument();
  });

  it('shows no runner select without the flag', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ runners: [buildRunnerSummary({ id: 4 })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(screen.queryByRole('combobox', { name: 'Runner' })).not.toBeInTheDocument();
  });

  it('without the flag offers only a switch back to Hosted for a workflow that names a runner', async () => {
    const workflow = makeWorkflow({ runnerId: 4 });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, { props: projectProps({ workflow }) });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(screen.queryByRole('combobox', { name: 'Runner' })).not.toBeInTheDocument();
    expect(screen.getByText(/external runners are not enabled for this company/)).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Switch to Hosted' }));
    expect(screen.queryByText(/external runners are not enabled for this company/)).not.toBeInTheDocument();

    const aggregate = await save(bodies);

    expect(aggregate.runnerId).toBeNull();
  });

  it('a selected base repository is sent in base_repository_ids on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ repositories: [{ id: 21, name: 'acme/api' }], workflow }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByPlaceholderText('Select repositories…'));
    await userEvent.click((await screen.findAllByRole('option', { name: 'acme/api' }))[0]);

    const aggregate = await save(bodies);

    expect(aggregate.config.base_repository_ids).toEqual([21]);
  });

  // Repositories narrow the project-wide set rather than adding to it, so this
  // picker must stay usable when the other four are disabled by "inherit all".
  it('keeps the base repository picker enabled while "inherit all project resources" is on', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        repositories: [{ id: 21, name: 'acme/api' }],
        workflow: makeWorkflow({ inheritAllProjectResources: true }),
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(await screen.findByPlaceholderText('Select repositories…')).toBeEnabled();
    expect(screen.getByPlaceholderText('Select tools…')).toBeDisabled();
  });

  it('offers no base cloud roles when the project has none', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ workflow: makeWorkflow(), awsOidcRoles: [], googleRoles: [], azureRoles: [] }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(await screen.findByRole('combobox', { name: 'Tools' })).toBeInTheDocument();
    expect(screen.queryByRole('combobox', { name: 'Cloud roles' })).not.toBeInTheDocument();
  });

  // "Inherit all" never attaches a role, so the role picker stays usable while it is on.
  it('base cloud roles are sent in base_aws_oidc_role_ids, base_google_role_ids and base_azure_role_ids on Save, with "inherit all" on', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: true });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow,
        awsOidcRoles: [buildAwsOidcRolePicker({ id: 31, name: 'prod-diagnose' })],
        googleRoles: [buildGoogleRolePicker({ id: 51, name: 'reports' })],
        azureRoles: [buildAzureRolePicker({ id: 71, name: 'ops' })],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('combobox', { name: 'Cloud roles' }));
    await userEvent.click(await screen.findByRole('option', { name: 'prod-diagnose (123456789012)' }));
    await userEvent.click(screen.getByRole('combobox', { name: 'Cloud roles' }));
    await userEvent.click(
      await screen.findByRole('option', { name: 'reports (reports-agent@acme-flow.iam.gserviceaccount.com)' }),
    );
    await userEvent.click(screen.getByRole('combobox', { name: 'Cloud roles' }));
    await userEvent.click(await screen.findByRole('option', { name: 'ops (6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f)' }));
    const aggregate = await save(bodies);

    expect(aggregate.config.base_aws_oidc_role_ids).toEqual([31]);
    expect(aggregate.config.base_google_role_ids).toEqual([51]);
    expect(aggregate.config.base_azure_role_ids).toEqual([71]);
  });

  // "Inherit all" never attaches an integration, so its picker stays usable while it is on.
  it('a base integration is sent in base_integration_ids on Save, with "inherit all" on', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: true });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ workflow, integrations: [buildIntegrationPicker({ id: 41, name: 'Coder (alice)' })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('combobox', { name: 'Integrations' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Coder (alice) (coder @ coder.example.com)' }));
    const aggregate = await save(bodies);

    expect(aggregate.config.base_integration_ids).toEqual([41]);
  });

  it('a repository selected on a session is sent in the step repositoryIds on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        repositories: [{ id: 21, name: 'acme/api' }],
        steps: [makeStep({ id: 1, name: 'Implement' })],
      }),
    });

    await userEvent.click(await screen.findByText('Implement'));
    // Mantine puts the aria-label on both the search input and the hidden value input.
    await userEvent.click((await screen.findAllByLabelText('Repositories'))[0]);
    await userEvent.click((await screen.findAllByRole('option', { name: 'acme/api' }))[0]);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].repositoryIds).toEqual([21]);
  });

  it('an asset selected on a session is sent in the step assetIds on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        assets: [{ id: 31, name: 'brand-guide.pdf' }],
        steps: [makeStep({ id: 1, name: 'Implement' })],
      }),
    });

    await userEvent.click(await screen.findByText('Implement'));
    await userEvent.click((await screen.findAllByLabelText('Assets'))[0]);
    await userEvent.click((await screen.findAllByRole('option', { name: 'brand-guide.pdf' }))[0]);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].assetIds).toEqual([31]);
  });

  it('toggling "Auto-run available" surfaces the "AUTO" badge and is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, allowNonInteractive: false })],
      }),
    });

    // With no asset specs, the first switch on the session panel is "Auto-run available".
    await userEvent.click(screen.getAllByRole('switch')[0]);

    expect(await screen.findByText('AUTO')).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].allowNonInteractive).toBe(true);
    expect(screen.getByText('AUTO')).toBeInTheDocument();
  });

  it('setting On Failure to "Retry" asks for a retry count from one, and both are sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, onFailure: 'fail', maxRetries: 0 })],
      }),
    });

    expect(screen.queryByRole('combobox', { name: 'Max retries' })).not.toBeInTheDocument();

    // The On Failure select has no accessible name; it is the combobox currently showing "Fail".
    const onFailureCombobox = screen.getAllByRole('combobox').find((cb) => cb.getAttribute('value') === 'Fail');
    await userEvent.click(onFailureCombobox!);
    await userEvent.click(await screen.findByRole('option', { name: 'Retry' }));

    const maxRetries = screen.getByRole('combobox', { name: 'Max retries' });
    expect(maxRetries).toHaveValue('1');
    await userEvent.click(maxRetries);
    await userEvent.click(await screen.findByRole('option', { name: '3' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ onFailure: 'retry', maxRetries: 3 });
  });

  it('choosing an Execution Environment sends the runtime and a cleared preferredModel on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            requiredAgentRuntime: 'claude_code',
            preferredModel: 'opus-9',
          }),
        ],
        agentModels: [
          {
            agentType: 'claude_code',
            models: [{ modelId: 'opus-9', displayName: 'Opus 9', reasoningEffortLevels: [] }],
          },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Required agent runtime' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Cursor CLI' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ requiredAgentRuntime: 'cursor_cli', preferredModel: null });
  });

  it('shows a step runtime set on the server without making a request', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, requiredAgentRuntime: 'claude_code' })],
        agentModels: [
          {
            agentType: 'claude_code',
            models: [{ modelId: 'opus-9', displayName: 'Opus 9', reasoningEffortLevels: [] }],
          },
        ],
      }),
    });

    // Claude Code is shown as the runtime value.
    expect(screen.getAllByText('Claude Code').length).toBeGreaterThan(0);

    await waitFor(() => expect(fetchSpy).not.toHaveBeenCalled());
  });

  it("a Preferred Model picked from the runtime's models is sent on Save", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, requiredAgentRuntime: 'claude_code' })],
        agentModels: [
          {
            agentType: 'claude_code',
            models: [{ modelId: 'opus-9', displayName: 'Opus 9', reasoningEffortLevels: [] }],
          },
          { agentType: 'cursor_cli', models: [{ modelId: 'gpt-x', displayName: 'GPT X', reasoningEffortLevels: [] }] },
        ],
      }),
    });

    await userEvent.click(screen.getAllByLabelText('Preferred model')[0]);
    expect(await screen.findByRole('option', { name: 'Opus 9' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'GPT X' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('option', { name: 'Opus 9' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].preferredModel).toBe('opus-9');
  });

  it('a step follows the profile setting until Interface picks a way, which is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Review', position: 1, interface: 'chat' })] }),
    });

    const sessionInterface = screen.getByRole('combobox', { name: 'Interface' });
    expect(sessionInterface).toHaveValue('Chat');
    await userEvent.click(sessionInterface);
    await userEvent.click(await screen.findByRole('option', { name: 'Profile setting' }));

    expect((await save(bodies)).steps[0].interface).toBeNull();
  });

  it("a Reasoning Effort offers the runtime's levels on a chosen model and is sent on Save", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'gemini_cli',
            preferredModel: 'gemini-3-pro',
          }),
        ],
        agentModels: [
          {
            agentType: 'gemini_cli',
            models: [
              { modelId: 'gemini-3-pro', displayName: 'Gemini 3 Pro', reasoningEffortLevels: ['low', 'high'] },
              { modelId: 'gemini-2.5-pro', displayName: 'Gemini 2.5 Pro', reasoningEffortLevels: [] },
            ],
          },
        ],
      }),
    });

    expect(screen.getByText("The CLI may lower or ignore a level the model doesn't support.")).toBeInTheDocument();
    await userEvent.click(screen.getByRole('combobox', { name: 'Reasoning effort' }));
    expect(await screen.findByRole('option', { name: 'Low' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Medium' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('option', { name: 'High' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].reasoningEffort).toBe('high');
  });

  it('a Reasoning Effort is disabled, with the reason, where the runtime and model take none', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'gemini_cli',
            preferredModel: 'gemini-2.5-pro',
          }),
        ],
        agentModels: [
          {
            agentType: 'gemini_cli',
            models: [
              { modelId: 'gemini-3-pro', displayName: 'Gemini 3 Pro', reasoningEffortLevels: ['low', 'high'] },
              { modelId: 'gemini-2.5-pro', displayName: 'Gemini 2.5 Pro', reasoningEffortLevels: [] },
            ],
          },
        ],
      }),
    });

    expect(screen.getByRole('combobox', { name: 'Reasoning effort' })).toBeDisabled();
    expect(screen.getByText('Gemini CLI has no reasoning-effort setting for gemini-2.5-pro.')).toBeInTheDocument();
  });

  it('a saved level the model does not take is shown as an error, not dropped', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-sonnet-4.6',
            reasoningEffort: 'xhigh',
          }),
        ],
        agentModels: KIRO_MODELS,
      }),
    });

    expect(
      screen.getByText(
        'Extra high is not available for Kiro CLI with claude-sonnet-4.6. Choose one of: Low, Medium, High, Max.',
      ),
    ).toBeInTheDocument();
    await userEvent.click(screen.getByRole('textbox', { name: 'Session name' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), ' 2');

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].reasoningEffort).toBe('xhigh');
  });

  it("switching to a model that doesn't take the level clears it, and keeps one it takes", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-opus-5.5',
            reasoningEffort: 'xhigh',
          }),
        ],
        agentModels: KIRO_MODELS,
      }),
    });
    const effort = () => screen.getByRole('combobox', { name: 'Reasoning effort' });
    const pickModel = async (name: string) => {
      await userEvent.click(screen.getByRole('combobox', { name: 'Preferred model' }));
      await userEvent.click(await screen.findByRole('option', { name }));
    };

    expect(effort()).toHaveValue('Extra high');
    await pickModel('Sonnet 4.6');
    expect(effort()).toHaveValue('');
    expect(screen.queryByText(/is not available for/)).not.toBeInTheDocument();

    await userEvent.click(effort());
    await userEvent.click(await screen.findByRole('option', { name: 'High' }));
    await pickModel('Opus 5.5');
    expect(effort()).toHaveValue('High');

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ preferredModel: 'claude-opus-5.5', reasoningEffort: 'high' });
  });

  it("a Reasoning Effort says the levels are unknown for a model the server doesn't list", () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-opus-9',
            reasoningEffort: 'high',
          }),
        ],
        agentModels: KIRO_MODELS,
      }),
    });

    expect(screen.getByRole('combobox', { name: 'Reasoning effort' })).toHaveValue('High');
    expect(
      screen.getByText("Kiro CLI doesn't list claude-opus-9, so its reasoning-effort levels are unknown."),
    ).toBeInTheDocument();
  });

  it('a Reasoning Effort is hidden while the model is left on Default', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Review', position: 1, requiredAgentRuntime: 'claude_code' })],
      }),
    });

    expect(screen.queryByRole('combobox', { name: 'Reasoning effort' })).not.toBeInTheDocument();
  });

  it('switching the runtime clears the model and the level with it', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'claude_code',
            preferredModel: 'claude-opus-5',
            reasoningEffort: 'max',
          }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Required agent runtime' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Kiro CLI' }));

    expect(screen.queryByRole('combobox', { name: 'Reasoning effort' })).not.toBeInTheDocument();
    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({
      requiredAgentRuntime: 'kiro_cli',
      preferredModel: null,
      reasoningEffort: null,
    });
  });

  it('a selected dependency shows the "↳ AFTER" badge in the sidebar and is sent by step key on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1, dependsOnStepIds: [] }),
          makeStep({ id: 2, name: 'Implement', position: 2, dependsOnStepIds: [] }),
        ],
      }),
    });

    // The Dependencies section is always visible — pick the other session.
    await userEvent.click(screen.getByPlaceholderText('Select sessions this session depends on…'));
    await userEvent.click(await screen.findByRole('option', { name: '2. Implement' }));

    // The sidebar card for session 1 now records the dependency.
    expect(await screen.findByText(/↳ AFTER\s*Implement/)).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].dependsOnStepIds).toEqual(['2']);
  });

  it('a sub-step added via the tree nav ghost row is sent as a new sub-step on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, subSteps: [] })] }),
    });

    await userEvent.click(screen.getByText('Add a step…'));
    await userEvent.type(screen.getByPlaceholderText('Step name…'), 'New step{Enter}');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].subSteps).toEqual([{ id: null, name: 'New step', instructions: null, required: true }]);
    expect(screen.getByText('New step')).toBeInTheDocument();
  });

  it('confirming a blank step name adds nothing', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, subSteps: [] })] }),
    });

    await userEvent.click(screen.getByText('Add a step…'));
    const ghostInput = screen.getByPlaceholderText('Step name…');
    // Whitespace-only entry is treated as empty — the ghost row just closes.
    await userEvent.type(ghostInput, '   {Enter}');

    expect(fetchSpy).not.toHaveBeenCalled();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
  });

  it('clicking a sub-step in the tree nav opens the StepEditorPanel', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            subSteps: [{ id: 11, name: 'Task Alpha', instructions: null, position: 1, required: true }],
          }),
        ],
      }),
    });

    // The sub-step label "a" appears in the tree nav; click to select it.
    await userEvent.click(screen.getByText('Task Alpha'));

    // StepEditorPanel renders with the "Step name…" placeholder input.
    expect(await screen.findByPlaceholderText('Step name…')).toBeInTheDocument();
  });

  it('adding an output asset spec reveals the Match pattern input and is sent in outputAssetSpecs on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: '+ Add output' }));

    // Output specs support a name pattern; the pattern input only renders there.
    expect(screen.getByPlaceholderText('e.g. report')).toBeInTheDocument();

    await userEvent.type(screen.getByPlaceholderText('e.g. report.md or reports/*.md'), 'out.md');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].outputAssetSpecs).toHaveLength(1);
    expect(aggregate.steps[0].outputAssetSpecs[0].name).toBe('out.md');
  });

  it('opens an archived workflow read-only and leads back to the archived list', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ readOnly: true, workflow: makeWorkflow({ archivedAt: '2026-10-23T14:33:48Z' }) }),
    });

    expect(
      screen.getByText('This workflow is archived, so it is read-only. Restore it from the Archived list to edit it.'),
    ).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Workflows' }));
    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/workflows?view=archived');
  });

  it('renders a read-only project workflow with disabled editing affordances', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        readOnly: true,
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
      }),
    });

    // Detail-panel session name input is present but disabled (no label — find by placeholder).
    expect(screen.getByPlaceholderText('Session name…')).toBeDisabled();

    // Run button is not shown in read-only mode.
    expect(screen.queryByRole('button', { name: 'Run' })).not.toBeInTheDocument();
  });

  it('reloads the page without its draft after a revert, so the editor shows the reverted workflow', async () => {
    const version = (number: number) => ({
      id: 100 + number,
      number,
      versionableType: 'Workflow',
      versionableId: 3,
      terminalSessionId: null,
      createdAt: '2026-09-25T10:00:00Z',
      event: 'saved',
      source: 'ui',
      author: { id: 1, name: 'Ada' },
      restoredFromNumber: null,
      baseline: false,
      duplicatedFromId: null,
      appliedFromDraft: false,
      disabledTriggerIds: [],
    });
    answerFetch({
      'GET /api/v1/projects/7/entity_versions': {
        versions: [version(2), version(1)],
        nextBefore: null,
        currentVersionNumber: 2,
      },
      'GET /api/v1/projects/7/entity_versions/101': {
        ...version(1),
        snapshot: { name: 'Release pipeline', steps: [] },
        previousSnapshot: null,
        currentSnapshot: { name: 'Release pipeline', steps: [] },
        currentVersionNumber: 2,
        references: {},
      },
      'POST /api/v1/projects/7/entity_versions/101/revert': { ...version(3), event: 'reverted', restoredFromNumber: 1 },
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.click(screen.getByRole('button', { name: 'History of Release pipeline' }));
    await userEvent.click(await screen.findByRole('button', { name: /v1 Saved/ }));
    await userEvent.click(await screen.findByRole('button', { name: 'Revert to v1' }));
    await userEvent.click(
      within(await screen.findByRole('dialog', { name: 'Revert to v1?' })).getByRole('button', { name: 'Revert' }),
    );

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(window.location.pathname, { preserveState: false }));
  });
});

const instructionsEditor = () => {
  const view = EditorView.findFromDOM(screen.getByRole('textbox', { name: 'Session instructions' }));
  if (!view) throw new Error('the session instructions editor is not mounted');
  return view;
};

/** Types "@<query>" at the end of the instructions and picks the row labelled `label`. */
async function pickReference(label: string, query = '') {
  const view = instructionsEditor();
  const at = view.state.doc.length;
  const text = `@${query}`;
  act(() => {
    view.dispatch({
      changes: { from: at, insert: text },
      selection: { anchor: at + text.length },
      userEvent: 'input.type',
    });
    startCompletion(view);
  });
  await waitFor(() => expect(currentCompletions(view.state).map((c) => c.label)).toContain(label));
  const index = currentCompletions(view.state).findIndex((c) => c.label === label);
  act(() => view.dispatch({ effects: setSelectedCompletion(index) }));
  // The list ignores Enter for a moment after it opens, so fast typing does not pick a row.
  await waitFor(() => {
    let accepted = false;
    act(() => {
      accepted = acceptCompletion(view);
    });
    expect(accepted).toBe(true);
  });
}

describe('Projects/Workflows/BuilderPage @ references and data-flow issues', () => {
  it('picking a project asset writes its token and attaches the asset to the session', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        assets: [buildAssetPicker({ id: 31, fileName: 'brand-guide.pdf', name: 'brand-guide.pdf' })],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Read ' })],
      }),
    });

    await pickReference('brand-guide.pdf', 'brand');

    expect(
      within(screen.getByRole('textbox', { name: 'Session instructions' })).getByText('brand-guide.pdf'),
    ).toBeInTheDocument();
    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({ instructions: 'Read {{asset:31}} ', assetIds: [31] });
  });

  it("picking another session's output makes this session run after it", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Collect',
            position: 1,
            outputAssetSpecs: [{ name: 'summary.md', assetType: 'file', required: true, namePattern: null }],
          }),
          makeStep({ id: 2, name: 'Report', position: 2 }),
        ],
      }),
    });
    await userEvent.click(screen.getByText('Report'));

    await pickReference('summary.md', 'sum');

    expect(await screen.findByText('Report now runs after Collect')).toBeInTheDocument();
    const aggregate = await save(bodies);
    expect(aggregate.steps[1]).toMatchObject({ instructions: '{{output:1:summary.md}} ', dependsOnStepIds: ['1'] });
  });

  it('picking a tool, a skill and a config item the session lacks attaches each of them', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [{ id: 41, name: 'Post to Slack', toolName: 'slack_post', scope: 'project' }],
        skills: [{ id: 51, name: 'House style', skillName: 'house-style' }],
        configItems: [{ id: 61, name: 'STAGING_URL', itemType: 'variable', description: null }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Use ' })],
      }),
    });

    await pickReference('Post to Slack', 'slack');
    await pickReference('House style', 'house');
    await pickReference('STAGING_URL', 'STAGING');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      instructions: 'Use {{tool:41}} {{skill:51}} {{config_item:61}} ',
      toolIds: [41],
      skillIds: [51],
      configItemIds: [61],
    });
  });

  it('treats an internal MCP server as attached when the workflow inherits every project resource', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow: makeWorkflow({ inheritAllProjectResources: true }),
        mcpServers: [{ id: 9, name: 'aixle-tools', transport: 'http', scope: 'internal' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Ask ' })],
      }),
    });

    await pickReference('aixle-tools', 'aixle');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({ instructions: 'Ask {{mcp:9}} ', mcpServerIds: [] });
  });

  it('sends the unsaved draft to the check after a data-flow edit and shows what it finds', async () => {
    const warning = {
      severity: 'warning',
      code: 'step_not_upstream',
      stepKey: '1',
      field: 'instructions',
      message: 'Draft spec mentions Implement, which does not run before it.',
      fix: { kind: 'add_dependency', stepKey: '2' },
    };
    const { checks } = answerSave(makeWorkflow(), [warning]);
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await pickReference('Implement');

    // A slow run can send a check for the bare `@` too; the one that counts carries the pick.
    await waitFor(() => expect(checks.map((check) => check.aggregate.steps[0].instructions)).toContain('{{step:2}} '), {
      timeout: 3000,
    });
    const problems = await screen.findByRole('list', { name: 'Problems in the instructions' });
    expect(within(problems).getByText(warning.message)).toBeInTheDocument();
  });

  it("saves a step's tool limit, under the workflow's own limit on the server", async () => {
    const bodies: SaveBody[] = [];
    answerFetch({
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      'GET /api/v1/projects/7/mcp_servers/7/tool_catalog': {
        tools: [
          { name: 'search_issues', description: null },
          { name: 'update_issue', description: null },
        ],
        source: 'catalog',
        fetchedAt: null,
        limitable: true,
        transport: 'http',
        oauth: false,
        credentialScope: 'shared',
      },
    });
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow: makeWorkflow({ baseMCPServerIds: [7], baseMCPToolLimits: { '7': ['search_issues'] } }),
        mcpServers: [{ id: 7, name: 'Tracker', transport: 'http', scope: 'project' }],
        steps: [makeStep({ id: 1, name: 'Read', position: 1, mcpServerIds: [7] })],
      }),
    });
    expect(screen.getByText('1 tool · workflow')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Limit the tools of Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tracker tools for this step' });
    await userEvent.click(within(dialog).getByRole('radio', { name: 'Only the tools I pick' }));
    await userEvent.click(await within(dialog).findByRole('checkbox', { name: 'update_issue' }));
    expect(within(dialog).getByText("Outside the workflow's limit · stays refused")).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save limit' }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].mcpToolLimits).toEqual({ '7': ['update_issue'] });
    expect(aggregate.config.base_mcp_tool_limits).toEqual({ '7': ['search_issues'] });
  });

  it("shows the saved workflow's issues with their fix, and counts errors in the tree", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        mcpServers: [{ id: 7, name: 'GitHub', transport: 'http', scope: 'project' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Open issues in {{mcp:7}}' })],
        issues: [
          {
            severity: 'error',
            code: 'ref_not_attached',
            stepKey: '1',
            field: 'instructions',
            message: 'Draft spec names GitHub, which this session does not receive.',
            fix: { kind: 'attach_mcp_server', mcpServerId: 7 },
          },
        ],
      }),
    });

    const problems = screen.getByRole('list', { name: 'Problems in the instructions' });
    expect(
      within(problems).getByText('Draft spec names GitHub, which this session does not receive.'),
    ).toBeInTheDocument();
    expect(screen.getByLabelText('1 problem')).toBeInTheDocument();

    await userEvent.click(within(problems).getByRole('button', { name: 'Attach GitHub' }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].mcpServerIds).toEqual([7]);
  });

  it('a renamed output keeps the references to it, and loses a pasted container prefix', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Collect',
            position: 1,
            outputAssetSpecs: [{ name: 'summary.md', assetType: 'file', required: true, namePattern: null }],
          }),
          makeStep({
            id: 2,
            name: 'Report',
            position: 2,
            dependsOnStepIds: [1],
            instructions: 'Read {{output:1:summary.md}}',
          }),
        ],
      }),
    });

    const name = screen.getByRole('textbox', { name: 'Output 1 name' });
    await userEvent.clear(name);
    await userEvent.type(name, '/workspace/outputs/final.md');
    await userEvent.tab();

    expect(name).toHaveValue('final.md');
    const aggregate = await save(bodies);
    expect(aggregate.steps[0].outputAssetSpecs[0].name).toBe('final.md');
    expect(aggregate.steps[1].instructions).toBe('Read {{output:1:final.md}}');
  });

  it('shows a viewer the instructions with their pills, read-only and without the picker', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        readOnly: true,
        projectPermissions: { canExecute: false, canManage: false, canManageCompany: false },
        assets: [buildAssetPicker({ id: 31, fileName: 'brand-guide.pdf', name: 'brand-guide.pdf' })],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Read {{asset:31}}' })],
      }),
    });

    expect(
      screen.getByText('You have view access to this project, so its workflows are read-only.'),
    ).toBeInTheDocument();
    const editor = screen.getByRole('textbox', { name: 'Session instructions' });
    expect(editor).toHaveAttribute('contenteditable', 'false');
    expect(within(editor).getByText('brand-guide.pdf')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
  });
});

// --- Drafts: a hidden copy edited in the same builder, applied onto the live workflow ---

const DRAFT_ROUTE = 'POST /api/v1/projects/7/workflows/3/draft';
const LIVE_URL = '/company/acme/projects/7/workflows/3/builder';
const DRAFT_URL = '/company/acme/projects/7/workflows/3/draft';

const liveWithDraft = { id: 30, updatedAt: '2026-11-20T10:00:00Z', updatedBy: 'Ada' };
const draftOf = (overrides: Record<string, unknown> = {}) => ({
  id: 3,
  name: 'Release pipeline',
  currentVersionNumber: 4,
  baseVersionNumber: 4,
  ...overrides,
});
// The draft's page: the draft's own row, and the live workflow it is a draft of.
const draftPageProps = (overrides: Record<string, unknown> = {}) =>
  projectProps({ workflow: makeWorkflow({ id: 30 }), draft: null, draftOf: draftOf(), ...overrides });

const renameFirstSession = () => userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');

describe('Projects/Workflows/BuilderPage drafts', () => {
  // The builder is a company page: its links name the company the tab is on.
  beforeEach(() => window.history.pushState({}, '', LIVE_URL));
  afterEach(() => window.history.pushState({}, '', '/'));

  it('asks before saving a workflow that triggers run, and Save to live saves it', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ activeTriggerCount: 2 }) });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });
    expect(
      within(prompt).getByText(
        '2 triggers or board columns start this workflow. Saving changes what they run from now on.',
      ),
    ).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    await userEvent.click(within(prompt).getByRole('button', { name: 'Save to live' }));

    await waitFor(() => expect(bodies).toHaveLength(1));
    expect(bodies[0].aggregate.steps[0].name).toBe('Draft spec!');
    expect(await screen.findByText('Saved as version 2')).toBeInTheDocument();
  });

  it('Save as draft sends the unsaved edits to a new draft and leaves for it without asking', async () => {
    const drafts: unknown[] = [];
    answerFetch({
      [CHECK_ROUTE]: { issues: [] },
      [DRAFT_ROUTE]: (init?: RequestInit) => {
        drafts.push(JSON.parse(String(init?.body)));
        return jsonResponse({ draftId: 30, url: DRAFT_URL }, 201);
      },
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps({ activeTriggerCount: 1 }) });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));
    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });
    expect(
      within(prompt).getByText(
        '1 trigger or board column starts this workflow. Saving changes what they run from now on.',
      ),
    ).toBeInTheDocument();
    await userEvent.click(within(prompt).getByRole('button', { name: 'Save as draft' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(DRAFT_URL));
    const [body] = drafts as { aggregate: Aggregate }[];
    expect(body.aggregate.steps.map((step) => [step.id, step.name])).toEqual([
      [1, 'Draft spec!'],
      [2, 'Implement'],
    ]);
    expect(visitHeld(DRAFT_URL)).toBe(false);
  });

  it('keeps the edits and says why when the draft cannot be made', async () => {
    answerFetch({
      [CHECK_ROUTE]: { issues: [] },
      [DRAFT_ROUTE]: jsonResponse(
        { code: 'draft_refused', message: 'This workflow already has a draft — open it instead' },
        422,
      ),
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps({ activeTriggerCount: 1 }) });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));
    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });
    await userEvent.click(within(prompt).getByRole('button', { name: 'Save as draft' }));

    expect(await screen.findByText('This workflow already has a draft — open it instead')).toBeInTheDocument();
    expect(router.visit).not.toHaveBeenCalled();
    expect(screen.getByDisplayValue('Draft spec!')).toBeInTheDocument();
  });

  it('shows the open draft on the live page, and does not offer to save into it', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ draft: liveWithDraft, activeTriggerCount: 1 }) });

    expect(
      screen.getByText(
        /^This workflow has an open draft, last changed .+ by Ada\. Triggers keep running this live version until the draft is applied\.$/,
      ),
    ).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open draft' })).toHaveAttribute('href', DRAFT_URL);
    expect(screen.queryByRole('button', { name: 'Edit in draft' })).not.toBeInTheDocument();

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));
    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });

    expect(
      within(prompt).getByText(
        'This workflow has an open draft. Applying it later will ask before replacing this change.',
      ),
    ).toBeInTheDocument();
    expect(within(prompt).queryByRole('button', { name: 'Save as draft' })).not.toBeInTheDocument();
  });

  it('Edit in draft waits for a clean editor, then opens the draft', async () => {
    const drafts: unknown[] = [];
    answerFetch({
      [DRAFT_ROUTE]: (init?: RequestInit) => {
        drafts.push(JSON.parse(String(init?.body)));
        return jsonResponse({ draftId: 30, url: DRAFT_URL }, 201);
      },
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Edit in draft' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(DRAFT_URL));
    expect(drafts).toEqual([{}]);
  });

  it('does not open a draft over unsaved edits on the live page', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await renameFirstSession();
    const editInDraft = screen.getByRole('button', { name: 'Edit in draft' });
    expect(editInDraft).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(editInDraft);

    expect(router.visit).not.toHaveBeenCalled();
  });

  it("on a draft's page says what runs where, test-runs the draft and leaves triggers to the live workflow", () => {
    window.history.pushState({}, '', `${DRAFT_URL}?tab=triggers`);
    renderAuthedPage(<BuilderPage />, {
      props: draftPageProps({ draftOf: draftOf({ currentVersionNumber: 5, baseVersionNumber: 4 }) }),
    });

    expect(
      screen.getByText(
        'Draft of “Release pipeline”. Triggers and board columns keep running the live workflow (v5); runs started here run this draft.',
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        'The live workflow changed after this draft was made (v4 → v5). Applying the draft replaces those changes too.',
      ),
    ).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open live workflow' })).toHaveAttribute('href', LIVE_URL);
    expect(screen.getByText('Draft')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Test run' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Run' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Edit in draft' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Triggers' })).not.toBeInTheDocument();
    // The Sessions tab opens instead of the Triggers one the link asked for.
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();
  });

  it("a test run is started from the draft and is named as the draft's", async () => {
    renderAuthedPage(<BuilderPage />, {
      props: draftPageProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Do the thing' })],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Test run' }));

    const drawer = await screen.findByRole('dialog');
    expect(drawer.textContent).toMatch(/Run:.*Release pipeline \(draft\)/);
  });

  it('applying the draft says which version it became and leaves for the live workflow', async () => {
    const applies: unknown[] = [];
    answerFetch({
      'POST /api/v1/projects/7/workflows/3/draft/apply': (init?: RequestInit) => {
        applies.push(JSON.parse(String(init?.body)));
        return { currentVersionNumber: 5, versionCreated: true, url: LIVE_URL };
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Apply' }));
    const confirm = await screen.findByRole('dialog', { name: 'Apply this draft to “Release pipeline”?' });
    expect(
      within(confirm).getByText('It becomes the live version, and triggers run it from then on.'),
    ).toBeInTheDocument();
    await userEvent.click(within(confirm).getByRole('button', { name: 'Apply' }));

    expect(await screen.findByText('Draft applied as version 5')).toBeInTheDocument();
    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(LIVE_URL));
    expect(applies).toEqual([{}]);
  });

  it('asks again when the live workflow changed since the draft was made, and Apply anyway overwrites it', async () => {
    const conflict =
      'The live workflow changed after this draft was made (v4 → v5). Applying the draft replaces those changes too.';
    const applies: { overwrite?: boolean }[] = [];
    answerFetch({
      'POST /api/v1/projects/7/workflows/3/draft/apply': (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as { overwrite?: boolean };
        applies.push(body);
        return body.overwrite
          ? { currentVersionNumber: 6, versionCreated: true, url: LIVE_URL }
          : jsonResponse(
              { code: 'live_changed', message: conflict, details: { baseVersionNumber: 4, liveVersionNumber: 5 } },
              409,
            );
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Apply' }));
    const confirm = await screen.findByRole('dialog', { name: 'Apply this draft to “Release pipeline”?' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Apply' }));

    expect(await within(confirm).findByText(conflict)).toBeInTheDocument();
    expect(router.visit).not.toHaveBeenCalled();

    await userEvent.click(within(confirm).getByRole('button', { name: 'Apply anyway' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(LIVE_URL));
    expect(applies).toEqual([{}, { overwrite: true }]);
    expect(screen.getByText('Draft applied as version 6')).toBeInTheDocument();
  });

  it('applying waits for unsaved edits to be saved into the draft', async () => {
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await renameFirstSession();
    const apply = screen.getByRole('button', { name: 'Apply' });
    expect(apply).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(apply);

    expect(screen.queryByRole('dialog', { name: /Apply this draft/ })).not.toBeInTheDocument();
  });

  it('discarding the draft deletes it and leaves for the live workflow, its unsaved edits with it', async () => {
    const deletes: string[] = [];
    answerFetch({
      'DELETE /api/v1/projects/7/workflows/3/draft': () => {
        deletes.push('draft');
        return { url: LIVE_URL };
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Discard draft' }));
    const confirm = await screen.findByRole('dialog', { name: 'Discard this draft?' });
    expect(within(confirm).getByText('The live workflow stays as it is.')).toBeInTheDocument();
    await userEvent.click(within(confirm).getByRole('button', { name: 'Discard' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(LIVE_URL));
    expect(deletes).toEqual(['draft']);
    expect(visitHeld(LIVE_URL)).toBe(false);
  });

  it('What will change compares the saved draft with the live workflow, a step it added included', async () => {
    answerFetch({
      'GET /api/v1/projects/7/workflows/3/draft/changes': {
        live: {
          name: 'Release pipeline',
          steps: [{ id: 1, name: 'Draft spec', instructions: 'Write it', depends_on_step_ids: [], sub_steps: [] }],
        },
        draft: {
          name: 'Release pipeline',
          steps: [
            { id: 1, name: 'Draft spec', instructions: 'Write it', depends_on_step_ids: [], sub_steps: [] },
            {
              id: 'new-31',
              name: 'Ship it',
              instructions: 'Deploy the release',
              depends_on_step_ids: [1],
              sub_steps: [{ id: 'new-77', name: 'Smoke test', instructions: null, required: true }],
            },
          ],
        },
        references: {},
        liveVersionNumber: 4,
        baseVersionNumber: 4,
        draftVersionNumber: 2,
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'What will change' }));
    const drawer = await screen.findByRole('dialog', { name: 'What will change' });

    expect(await within(drawer).findByText('Ship it')).toBeInTheDocument();
    expect(within(drawer).getAllByText('added')).not.toHaveLength(0);
    expect(within(drawer).getByLabelText('added: Deploy the release')).toBeInTheDocument();
    expect(within(drawer).getByText('Smoke test')).toBeInTheDocument();
  });

  it('What will change says so when the draft changes nothing yet', async () => {
    const snapshot = { name: 'Release pipeline', steps: [{ id: 1, name: 'Draft spec', sub_steps: [] }] };
    answerFetch({
      'GET /api/v1/projects/7/workflows/3/draft/changes': {
        live: snapshot,
        draft: snapshot,
        references: {},
        liveVersionNumber: 4,
        baseVersionNumber: 4,
        draftVersionNumber: 1,
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'What will change' }));

    expect(
      await within(await screen.findByRole('dialog', { name: 'What will change' })).findByText('No changes yet'),
    ).toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage model suggestions', () => {
  const SUGGEST_ROUTE = 'POST /api/v1/projects/7/workflows/3/model_suggestions';
  const verdict = { fits: true, reason: null, weakAt: [] };
  const suggestions = {
    steps: [
      {
        key: '1',
        name: 'Draft spec',
        rated: true,
        difficulty: 0.3,
        rung: 'simple',
        kinds: [],
        decidingGroups: [],
        verdicts: { haiku: verdict, sonnet: verdict },
      },
    ],
    runtimes: [
      {
        agentType: 'claude_code',
        label: 'Claude Code',
        models: [
          { modelId: 'claude-haiku-5-5', displayName: 'Haiku' },
          { modelId: 'claude-sonnet-5-5', displayName: 'Sonnet' },
        ],
        ladder: { simple: null, moderate: null, hard: null },
        picks: { '1': { modelId: 'claude-haiku-5-5', fallback: false, alsoFits: [], ruledOut: [] } },
      },
    ],
    modelKeys: { 'claude-haiku-5-5': 'haiku', 'claude-sonnet-5-5': 'sonnet' },
    models: {
      haiku: {
        name: 'Claude Haiku 5.5',
        vendor: 'anthropic',
        level: 1980,
        price: null,
        blendedPrice: 0.2,
        basedOn: { benchmarks: 1, sources: 1 },
        categories: {},
      },
      sonnet: {
        name: 'Claude Sonnet 5.5',
        vendor: 'anthropic',
        level: 2239,
        price: null,
        blendedPrice: 4,
        basedOn: { benchmarks: 1, sources: 1 },
        categories: {},
      },
    },
    bars: {
      simple: { level: 1980, model: 'haiku' },
      moderate: { level: 2239, model: 'sonnet' },
      hard: { level: 2239, model: 'sonnet' },
    },
    groups: {},
  };

  it('is offered only where the deployment can rate steps', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    expect(screen.queryByRole('button', { name: 'Suggest models' })).not.toBeInTheDocument();
  });

  it('applies a suggestion to the editor, which then has a change to save', async () => {
    const agentModels = [
      {
        agentType: 'claude_code',
        defaultModel: 'claude-sonnet-5-5',
        models: [
          { modelId: 'claude-haiku-5-5', displayName: 'Haiku', reasoningEffortLevels: [] },
          { modelId: 'claude-sonnet-5-5', displayName: 'Sonnet', reasoningEffortLevels: [] },
        ],
      },
    ];
    answerFetch({ [SUGGEST_ROUTE]: suggestions });
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        modelSuggestionsAvailable: true,
        agentModels,
        defaultAgentRuntime: 'claude_code',
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
      }),
    });
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();

    await userEvent.click(screen.getByRole('button', { name: 'Suggest models' }));
    const row = await screen.findByRole('group', { name: 'Draft spec' });
    expect(within(row).getByText('also pins it to Claude Code')).toBeInTheDocument();
    await userEvent.click(within(row).getByRole('button', { name: 'Use Claude Haiku 5.5' }));
    await userEvent.click(screen.getByRole('button', { name: 'Done' }));

    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
    expect(screen.getByRole('combobox', { name: 'Required agent runtime' })).toHaveValue('Claude Code');
    expect(screen.getByRole('combobox', { name: 'Preferred model' })).toHaveValue('Haiku');
  });
});
