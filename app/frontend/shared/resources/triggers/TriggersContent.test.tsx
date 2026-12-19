import '@testing-library/jest-dom/vitest';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildChatChannel } from 'test/factories/chatChannel';
import {
  buildChatActionTrigger,
  buildChatTrigger,
  buildEmailTrigger,
  buildPullRequestTrigger,
  buildTriggerRepository,
} from 'test/factories/trigger';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { TriggersContent } from './TriggersContent';
import type { Trigger } from './types';

// Trigger is a local interface (no Typelizer type, so no factory exists); these literals match it.
const workflows = [
  { id: 3, name: 'Intake' },
  { id: 4, name: 'Release' },
];

const triggers: Trigger[] = [
  {
    id: 1,
    kind: 'column',
    source: 'board',
    event_type: 'board.column_changed',
    column_name: 'Backlog',
    trigger_mode: 'auto',
    cooldown_seconds: 5,
    enabled: true,
    workflow_id: 3,
    workflow_name: 'Intake',
    created_by: { id: 1, name: 'Ida Ferris' },
  },
  buildChatTrigger({
    filter_predicate: { provider: 'slack', text: { op: 'contains', value: 'ship' } },
    workflow_id: 4,
    workflow_name: 'Release',
    created_by: { id: 1, name: 'Ida Ferris' },
  }),
  {
    id: 2,
    kind: 'webhook',
    source: 'webhook',
    event_type: 'webhook.abc',
    filter_predicate: {},
    verification_strategy: 'shared_token',
    enabled: false,
    workflow_id: 4,
    workflow_name: 'Release',
    created_by: null,
  },
];

const json = (body: unknown, status = 200): Response =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

function installFetch(list: Trigger[] = triggers, opts: { patchOk?: boolean } = {}) {
  return vi.spyOn(globalThis, 'fetch').mockImplementation((_input, init) => {
    if (init?.method === 'DELETE') return Promise.resolve(json({}));
    if (init?.method === 'PATCH') return Promise.resolve(json({}, opts.patchOk === false ? 422 : 200));
    return Promise.resolve(json({ triggers: list }));
  });
}

const render = (props: Record<string, unknown> = {}) =>
  renderPage(<TriggersContent projectId={7} workflows={workflows} columns={[]} trackers={[]} />, { props });

afterEach(() => {
  vi.restoreAllMocks();
});

describe('TriggersContent', () => {
  it('lists every trigger of the project with the workflow it starts', async () => {
    const fetchSpy = installFetch();
    render();

    const column = await screen.findByRole('article', { name: 'Task enters "Backlog"' });
    expect(fetchSpy).toHaveBeenCalledWith('/api/v1/projects/7/triggers', expect.anything());
    expect(within(column).getByRole('link', { name: 'Intake' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflows/3/builder?tab=triggers',
    );
    const chat = screen.getByRole('article', { name: 'Slack message contains "ship"' });
    expect(within(chat).getByText('SLACK.MESSAGE')).toBeInTheDocument();
    expect(within(chat).getByText('Slack · #deploys')).toBeInTheDocument();
    expect(screen.getByText('verification: shared_token')).toBeInTheDocument();
    expect(screen.getByText(/A workflow can also be started by hand/)).toBeInTheDocument();
  });

  it('filters by source, chat messenger included, and by workflow', async () => {
    installFetch();
    render();
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by source' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Chat · Slack' }));
    expect(screen.getAllByRole('article')).toHaveLength(1);
    expect(screen.getByText('1 of 3')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by source' }));
    await userEvent.click(await screen.findByRole('option', { name: 'All sources' }));
    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by workflow' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Intake' }));
    expect(screen.getAllByRole('article').map((a) => a.getAttribute('aria-label'))).toEqual(['Task enters "Backlog"']);
  });

  it('names a button-click trigger by the button it listens for', async () => {
    const owned = { workflow_id: 4, workflow_name: 'Release', created_by: { id: 1, name: 'Ida Ferris' } };
    installFetch([
      buildChatActionTrigger(owned),
      buildChatActionTrigger({
        ...owned,
        id: 5,
        filter_predicate: {
          provider: 'slack',
          'action.id': { op: 'starts_with', value: 'review_' },
          'action.value': { op: 'contains', value: 'PR' },
        },
      }),
      buildChatActionTrigger({
        ...owned,
        id: 6,
        filter_predicate: { provider: 'slack', 'action.id': { op: 'regex', value: '^deploy_(eu|us)$' } },
      }),
    ]);
    render();

    const exact = await screen.findByRole('article', { name: 'Button review_approve clicked' });
    expect(within(exact).getByText('SLACK.BUTTON_CLICKED')).toBeInTheDocument();
    expect(within(exact).getByText('Slack · #deploys')).toBeInTheDocument();
    expect(
      screen.getByRole('article', { name: 'Button starting with review_ clicked with value containing "PR"' }),
    ).toBeInTheDocument();
    expect(screen.getByRole('article', { name: 'Button matching ^deploy_(eu|us)$ clicked' })).toBeInTheDocument();
  });

  it('files pull-request triggers under their own source, with the repository each listens to', async () => {
    const review = buildPullRequestTrigger({
      id: 7,
      repository_id: 8,
      workflow_id: 3,
      workflow_name: 'Intake',
      created_by: { id: 1, name: 'Ida Ferris' },
    });
    installFetch([...triggers, review]);
    renderPage(
      <TriggersContent
        projectId={7}
        workflows={workflows}
        columns={[]}
        trackers={[]}
        repositories={[buildTriggerRepository()]}
      />,
    );

    const card = await screen.findByRole('article', { name: 'Review submitted' });
    expect(within(card).getByText('acme/storefront · ignores Aixle changes')).toBeInTheDocument();
    expect(within(card).getByText('Runs as Ida Ferris')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by source' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Pull request' }));

    expect(screen.getAllByRole('article')).toHaveLength(1);
    expect(screen.getByText('1 of 4')).toBeInTheDocument();
  });

  it('files email triggers under Email, with the address each listens on', async () => {
    const intake = buildEmailTrigger({
      workflow_id: 3,
      workflow_name: 'Intake',
      created_by: { id: 1, name: 'Ida Ferris' },
    });
    installFetch([...triggers, intake]);
    render();

    const card = await screen.findByRole('article', { name: 'Deck review' });
    expect(within(card).getByText('k7f3q9m2xa4tb8wd@in.flow.example.com')).toBeInTheDocument();
    expect(within(card).getByText('Runs as Ida Ferris')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by source' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Email' }));

    expect(screen.getAllByRole('article').map((a) => a.getAttribute('aria-label'))).toEqual(['Deck review']);
    expect(screen.getByText('1 of 4')).toBeInTheDocument();
  });

  it('offers an email trigger in the form once the deployment receives email', async () => {
    installFetch();
    renderPage(
      <TriggersContent projectId={7} workflows={workflows} columns={[]} trackers={[]} emailTriggersAvailable />,
    );
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    await userEvent.click(screen.getByRole('button', { name: 'Add trigger' }));
    await userEvent.click(screen.getByDisplayValue('Task enters column'));
    await userEvent.click(await screen.findByRole('option', { name: 'Email' }));

    expect(
      screen.getByText('Flow generates the address when the trigger is saved: random, so nobody can guess it.'),
    ).toBeInTheDocument();
  });

  it('switches a trigger off through its own workflow, and has no switch on a column trigger', async () => {
    const fetchSpy = installFetch();
    render();
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    expect(screen.queryByRole('switch', { name: 'Enable Task enters "Backlog"' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('switch', { name: 'Enable Slack message contains "ship"' }));

    await waitFor(() =>
      expect(fetchSpy).toHaveBeenCalledWith(
        '/api/v1/projects/7/workflows/4/triggers/2',
        expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ trigger: { enabled: false } }) }),
      ),
    );
    await waitFor(() =>
      expect(screen.getByRole('switch', { name: 'Enable Slack message contains "ship"' })).not.toBeChecked(),
    );
  });

  it('says which chat trigger needs a channel, keeps it off, and shows why switching it on was refused', async () => {
    const waiting = buildChatTrigger({
      id: 5,
      chat_provider: 'teams',
      chat_channel: null,
      filter_predicate: { provider: 'teams' },
      enabled: false,
      workflow_id: 4,
    });
    const general = buildChatTrigger({
      id: 6,
      chat_provider: 'teams',
      chat_channel: buildChatChannel({ id: 21, label: 'General', team_name: 'Sales', provider: 'teams' }),
      filter_predicate: { provider: 'teams', text: { op: 'contains', value: 'deploy' } },
      enabled: false,
      workflow_id: 4,
    });
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockImplementation((_input, init) =>
        Promise.resolve(
          init?.method === 'PATCH'
            ? json({ code: 'validation_failed', message: 'Chat channel is not connected to this project' }, 422)
            : json({ triggers: [waiting, general] }),
        ),
      );
    render();

    const card = await screen.findByRole('article', { name: 'Any Microsoft Teams message' });
    expect(within(card).getByText('Needs a channel')).toBeInTheDocument();
    expect(within(card).getByRole('switch')).toBeDisabled();
    const other = screen.getByRole('article', { name: 'Microsoft Teams message contains "deploy"' });
    expect(within(other).getByText('Microsoft Teams · Sales / General')).toBeInTheDocument();
    expect(within(other).queryByText('Needs a channel')).not.toBeInTheDocument();

    await userEvent.click(within(other).getByRole('switch'));

    expect(await screen.findByText('Chat channel is not connected to this project')).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledWith(
      '/api/v1/projects/7/workflows/4/triggers/6',
      expect.objectContaining({ method: 'PATCH' }),
    );
    expect(within(other).getByRole('switch')).not.toBeChecked();
  });

  it('deletes a column trigger only after confirmation, with the column kind', async () => {
    const fetchSpy = installFetch();
    render();
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    await userEvent.click(screen.getByRole('button', { name: 'Delete Task enters "Backlog"' }));
    expect(fetchSpy).not.toHaveBeenCalledWith(expect.anything(), expect.objectContaining({ method: 'DELETE' }));
    await userEvent.click(await screen.findByRole('button', { name: 'Delete' }));

    await waitFor(() =>
      expect(fetchSpy).toHaveBeenCalledWith(
        '/api/v1/projects/7/workflows/3/triggers/1?kind=column',
        expect.objectContaining({ method: 'DELETE' }),
      ),
    );
    await waitFor(() =>
      expect(screen.queryByRole('article', { name: 'Task enters "Backlog"' })).not.toBeInTheDocument(),
    );
  });

  it('opens the form with a workflow picker to add a trigger', async () => {
    installFetch();
    render();
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    await userEvent.click(screen.getByRole('button', { name: 'Add trigger' }));

    expect(screen.getByRole('combobox', { name: 'Workflow' })).toBeInTheDocument();
  });

  it('opens the trigger a link names in the form once the list loads, and only that kind', async () => {
    installFetch();
    renderPage(
      <TriggersContent
        projectId={7}
        workflows={workflows}
        columns={[]}
        trackers={[]}
        openTrigger={{ kind: 'column', id: 1 }}
      />,
    );

    expect(await screen.findByText('Edit trigger')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Update trigger' })).toBeInTheDocument();
  });

  it('opens no form when the trigger a link names is not in the list', async () => {
    installFetch();
    renderPage(
      <TriggersContent
        projectId={7}
        workflows={workflows}
        columns={[]}
        trackers={[]}
        openTrigger={{ kind: 'column', id: 2 }}
      />,
    );
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    expect(screen.queryByText('Edit trigger')).not.toBeInTheDocument();
  });

  it('hides every write control from a read-only viewer', async () => {
    installFetch();
    render({ projectPermissions: { canExecute: false, canManage: false } });
    await screen.findByRole('article', { name: 'Task enters "Backlog"' });

    expect(screen.queryByRole('button', { name: 'Add trigger' })).not.toBeInTheDocument();
    expect(screen.queryByRole('switch')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^Delete / })).not.toBeInTheDocument();
  });

  it('says so when the project has no trigger yet', async () => {
    installFetch([]);
    render();

    expect(await screen.findByText('No triggers')).toBeInTheDocument();
    expect(screen.getByText('Nothing starts a workflow of this project on its own yet.')).toBeInTheDocument();
  });
});
