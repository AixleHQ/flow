import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { act } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { buildRunnerEnvironment } from 'test/factories/runner';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import type { RunnerPaths } from './runnerConfig';
import { ENVIRONMENTS_REFRESH_MS, RunnerEnvironments } from './RunnerEnvironments';

const runner = { id: 9 };
const paths: Pick<RunnerPaths, 'revokeMachine' | 'rebuildMachine'> = {
  revokeMachine: (id, machineId) => `/company/settings/runners/${id}/machines/${machineId}/revoke`,
  rebuildMachine: (id, machineId) => `/company/settings/runners/${id}/machines/${machineId}/rebuild`,
};

const renderEnvironments = (
  environments: ReturnType<typeof buildRunnerEnvironment>[],
  props: { canManage?: boolean; rebuildable?: boolean } = {},
) =>
  renderAuthedPage(
    <RunnerEnvironments
      environments={environments}
      runner={runner}
      paths={paths}
      canManage={props.canManage ?? true}
      rebuildable={props.rebuildable ?? true}
    />,
  );

describe('RunnerEnvironments', () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it('shows every state an environment goes through, with its reason', () => {
    renderEnvironments([
      buildRunnerEnvironment({ id: 1, key: 'coder-00000001', state: 'provisioning', lastHeartbeatAt: null }),
      buildRunnerEnvironment({ id: 2, key: 'coder-00000002', state: 'booting', lastHeartbeatAt: null }),
      buildRunnerEnvironment({ id: 3, key: 'coder-00000003', state: 'idle' }),
      buildRunnerEnvironment({ id: 4, key: 'coder-00000004', state: 'idle', busy: true, sessionId: 31 }),
      buildRunnerEnvironment({
        id: 5,
        key: 'coder-00000005',
        state: 'failed',
        stateReason: 'The workspace has no systemd, which the runner service needs',
      }),
      buildRunnerEnvironment({ id: 6, key: 'coder-00000006', state: 'tearing_down', stateReason: 'revoked' }),
      buildRunnerEnvironment({ id: 7, key: 'coder-00000007', state: 'gone', stateReason: 'revoked' }),
    ]);

    const rows = screen.getAllByRole('row').slice(1);
    expect(within(rows[0]).getByText('Provisioning')).toBeInTheDocument();
    expect(within(rows[0]).getByText('Never')).toBeInTheDocument();
    expect(within(rows[1]).getByText('Booting')).toBeInTheDocument();
    expect(within(rows[2]).getByText('Idle')).toBeInTheDocument();
    expect(within(rows[2]).getByText('Connected, no session')).toBeInTheDocument();
    expect(within(rows[3]).getByText('Busy')).toBeInTheDocument();
    expect(within(rows[4]).getByText('Failed')).toBeInTheDocument();
    expect(
      within(rows[4]).getByText('The workspace has no systemd, which the runner service needs'),
    ).toBeInTheDocument();
    expect(within(rows[5]).getByText('Tearing down')).toBeInTheDocument();
    expect(within(rows[5]).getByText('revoked')).toBeInTheDocument();
    expect(within(rows[6]).getByText('Gone')).toBeInTheDocument();
  });

  it('links the session that an environment holds and the workspace in Coder, and shows the version', () => {
    renderEnvironments([
      buildRunnerEnvironment({ state: 'idle', busy: true, sessionId: 31, sessionProjectId: 4 }),
      buildRunnerEnvironment({
        id: 12,
        key: 'coder-ee',
        state: 'idle',
        busy: true,
        sessionId: 32,
        sessionProjectId: null,
      }),
      buildRunnerEnvironment({ id: 13, key: 'coder-ff', workspaceUrl: null, runnerVersion: null }),
    ]);

    const rows = screen.getAllByRole('row').slice(1);
    expect(within(rows[0]).getByRole('link', { name: 'Session 31' })).toHaveAttribute(
      'href',
      expect.stringMatching(/\/projects\/4\/sessions\/31$/),
    );
    expect(within(rows[1]).getByRole('link', { name: 'Session 32' })).toHaveAttribute(
      'href',
      expect.stringMatching(/\/sessions\/32$/),
    );
    expect(within(rows[0]).getByRole('link', { name: 'Open workspace in Coder' })).toHaveAttribute(
      'href',
      'https://coder.example.com/@svc/pool-ab12cd34',
    );
    expect(within(rows[0]).getByText('0.2.0')).toBeInTheDocument();
    expect(within(rows[2]).queryByRole('link')).not.toBeInTheDocument();
    expect(within(rows[2]).getAllByText('—')).toHaveLength(2);
  });

  it('offers Rebuild on an environment with no session, and Revoke on every one that is not gone', () => {
    renderEnvironments([
      buildRunnerEnvironment({ id: 1, state: 'idle' }),
      buildRunnerEnvironment({ id: 2, state: 'idle', busy: true, sessionId: 5 }),
      buildRunnerEnvironment({ id: 3, state: 'failed', stateReason: 'boom' }),
      buildRunnerEnvironment({ id: 4, state: 'tearing_down' }),
      buildRunnerEnvironment({ id: 5, state: 'gone' }),
    ]);

    const rows = screen.getAllByRole('row').slice(1);
    const actions = rows.map((row) =>
      within(row)
        .queryAllByRole('button')
        .map((button) => button.textContent),
    );
    expect(actions).toEqual([['Rebuild', 'Revoke'], ['Revoke'], ['Rebuild', 'Revoke'], ['Revoke'], []]);
  });

  it('has no Rebuild for a type that cannot rebuild, and no action for someone who cannot manage the runner', () => {
    const { unmount } = renderEnvironments([buildRunnerEnvironment()], { rebuildable: false });
    expect(screen.queryByRole('button', { name: 'Rebuild' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Revoke' })).toBeInTheDocument();
    unmount();

    renderEnvironments([buildRunnerEnvironment()], { canManage: false });
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
  });

  it('posts Rebuild once confirmed', async () => {
    vi.useRealTimers();
    renderEnvironments([buildRunnerEnvironment({ id: 3 })]);
    const user = userEvent.setup();

    await user.click(screen.getByRole('button', { name: 'Rebuild' }));
    expect(
      await screen.findByText(/its workspace is deleted, and the next session gets a new one/),
    ).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();
    await user.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Rebuild' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/settings/runners/9/machines/3/rebuild',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('posts Revoke once confirmed', async () => {
    vi.useRealTimers();
    renderEnvironments([buildRunnerEnvironment({ id: 3 })]);
    const user = userEvent.setup();

    await user.click(screen.getByRole('button', { name: 'Revoke' }));
    expect(await screen.findByText(/The session it holds, if any, ends now/)).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();
    await user.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Revoke' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/settings/runners/9/machines/3/revoke',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('says so when there is no environment, and asks for the runner and its environments again every few seconds', () => {
    renderEnvironments([]);
    expect(screen.getByText(/No environment yet/)).toBeInTheDocument();

    act(() => {
      vi.advanceTimersByTime(ENVIRONMENTS_REFRESH_MS);
    });
    expect(router.reload).toHaveBeenCalledWith({ only: ['runner', 'environments'] });
  });
});
