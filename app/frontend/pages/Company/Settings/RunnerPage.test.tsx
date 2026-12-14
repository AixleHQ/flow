import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import {
  buildCoderRunner,
  buildCoderTypeOption,
  buildRunner,
  buildRunnerEnvironment,
  buildRunnerTypeOption,
} from 'test/factories/runner';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import RunnerPage from './RunnerPage';

const runner = buildRunner({
  id: 5,
  name: 'gpu-box',
  status: 'connected',
  maxConcurrency: 4,
  createdByName: 'Grace Hopper',
  config: { container: { network: 'host', extra_mounts: [{ source: '/opt', target: '/opt' }] } },
});

const render = (props: Record<string, unknown> = {}) =>
  renderAuthedPage(<RunnerPage />, {
    props: {
      runner,
      machines: [],
      runnerTypes: [buildRunnerTypeOption()],
      canManage: true,
      features: { externalRunners: true },
      ...props,
    },
  });

describe('Company/Settings/RunnerPage', () => {
  it('shows the runner, its limits, capabilities and the options that widen access', () => {
    render();

    expect(screen.getByRole('heading', { level: 1, name: 'gpu-box' })).toBeInTheDocument();
    expect(screen.getByText('Grace Hopper')).toBeInTheDocument();
    expect(screen.getByText('4')).toBeInTheDocument();
    expect(screen.getByText('Provisionable: no')).toBeInTheDocument();
    expect(screen.getByText('Shares the machine’s network (network: host)')).toBeInTheDocument();
    expect(screen.getByText('Mounts /opt at /opt, read-only')).toBeInTheDocument();
    expect(screen.getByText('container.network')).toBeInTheDocument();
  });

  it('lists the machines of a manual runner, with Revoke on each', () => {
    render({
      machines: [
        {
          id: 1,
          key: 'aixle-r5-ab12cd34',
          displayName: 'mac-studio',
          os: 'darwin',
          arch: 'arm64',
          runnerVersion: '0.2.0',
          stateReason: null,
          lastHeartbeatAt: '2026-11-12T10:00:00Z',
          createdAt: '2026-11-12T09:00:00Z',
          firstSeenIp: '203.0.113.7',
          createdByName: 'Grace Hopper',
          revokedByOperator: false,
          state: 'idle',
        },
      ],
    });

    const machines = screen.getByRole('table', { name: 'Machines' });
    expect(within(machines).getByText('mac-studio')).toBeInTheDocument();
    expect(within(machines).getByText('Idle')).toBeInTheDocument();
    expect(within(machines).getByText('203.0.113.7')).toBeInTheDocument();
    expect(within(machines).getAllByRole('button')).toHaveLength(1);
    expect(within(machines).getByRole('button', { name: 'Revoke' })).toBeInTheDocument();
  });

  it('disables a runner for someone who may manage it', async () => {
    const user = userEvent.setup();
    render();

    await user.click(screen.getByRole('button', { name: 'Disable' }));
    expect(router.post).toHaveBeenCalledWith('/company/settings/runners/5/disable', {}, expect.anything());
    expect(screen.queryByRole('button', { name: 'Enable' })).not.toBeInTheDocument();
  });

  it('revokes a runner once confirmed', async () => {
    const user = userEvent.setup();
    render();

    await user.click(screen.getByRole('button', { name: 'Revoke' }));
    const revoke = await screen.findByRole('dialog', { name: 'Revoke runner' });
    await user.click(within(revoke).getByRole('button', { name: 'Revoke' }));
    expect(router.post).toHaveBeenCalledWith('/company/settings/runners/5/revoke', {}, expect.anything());
  });

  it('deletes a runner once confirmed', async () => {
    const user = userEvent.setup();
    render();

    await user.click(screen.getByRole('button', { name: 'Delete' }));
    const remove = await screen.findByRole('dialog', { name: 'Delete runner' });
    await user.click(within(remove).getByRole('button', { name: 'Delete' }));
    expect(router.delete).toHaveBeenCalledWith('/company/settings/runners/5', expect.anything());
  });

  it('offers Enable on a disabled runner and opens the edit form without the type step', async () => {
    const user = userEvent.setup();
    render({ runner: { ...runner, status: 'disabled' } });

    expect(screen.queryByRole('button', { name: 'Disable' })).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Enable' }));
    expect(router.post).toHaveBeenCalledWith('/company/settings/runners/5/enable', {}, expect.anything());

    await user.click(screen.getByRole('button', { name: 'Edit' }));
    const dialog = await screen.findByRole('dialog', { name: 'Edit gpu-box' });
    expect(within(dialog).queryByRole('radio', { name: 'Manual' })).not.toBeInTheDocument();
  });

  it('hides Edit on a revoked runner, since revoke is final', () => {
    render({ runner: { ...runner, status: 'revoked' } });

    expect(screen.getByRole('button', { name: 'Delete' })).toBeInTheDocument();
    ['Edit', 'Disable', 'Enable', 'Revoke'].forEach((name) =>
      expect(screen.queryByRole('button', { name })).not.toBeInTheDocument(),
    );
  });

  it('hides every manage action without canManage', () => {
    render({ canManage: false });

    expect(screen.getByRole('heading', { level: 1, name: 'gpu-box' })).toBeInTheDocument();
    ['Edit', 'Disable', 'Enable', 'Revoke', 'Delete'].forEach((name) =>
      expect(screen.queryByRole('button', { name })).not.toBeInTheDocument(),
    );
  });

  it('renders nothing of the runner with the flag off', () => {
    render({ features: { externalRunners: false } });

    expect(screen.queryByRole('heading', { name: 'gpu-box' })).not.toBeInTheDocument();
  });

  it('keeps the reuse policy’s explanation behind a hint and the scrub warnings in view', () => {
    render({ runner: { ...runner, reusePolicy: 'reset' } });

    expect(screen.queryByText(/A reset after every session/)).not.toBeInTheDocument();
    expect(
      screen.getByRole('img', { name: /A reset after every session\. The workspace and cache volumes are wiped/ }),
    ).toBeInTheDocument();
    expect(screen.getByRole('img', { name: /A scrub removes the session container/ })).toBeInTheDocument();
    expect(screen.getByText(/the next session on a machine may belong to another project/)).toBeInTheDocument();
    expect(screen.getByText(/A writable host mount .* is outside every policy/)).toBeInTheDocument();
    expect(screen.queryByText(/A scrub removes the session container/)).not.toBeInTheDocument();
  });

  it('offers Add machine on a live manual runner to someone who may manage it, and not otherwise', () => {
    const view = render();
    expect(screen.getByRole('button', { name: 'Add machine' })).toBeInTheDocument();
    view.unmount();

    const utils = render({ canManage: false });
    expect(screen.queryByRole('button', { name: 'Add machine' })).not.toBeInTheDocument();
    utils.unmount();

    render({ runner: buildRunner({ id: 5, name: 'gpu-box', status: 'revoked' }) });
    expect(screen.queryByRole('button', { name: 'Add machine' })).not.toBeInTheDocument();
  });
});

describe('Company/Settings/RunnerPage for a coder runner', () => {
  const coder = buildCoderRunner({ id: 9, name: 'cloud-farm', maxEnvironments: 3 });

  const renderCoder = (props: Record<string, unknown> = {}) =>
    renderAuthedPage(<RunnerPage />, {
      props: {
        runner: coder,
        machines: [],
        environments: [],
        runnerTypes: [buildRunnerTypeOption(), buildCoderTypeOption()],
        canManage: true,
        features: { externalRunners: true },
        ...props,
      },
    });

  it('shows the integration, a fresh runner, and Environments in place of Machines', () => {
    renderCoder();

    expect(screen.getByText('Coder integration')).toBeInTheDocument();
    expect(screen.getByText('Coder (svc)')).toBeInTheDocument();
    expect(screen.getByText('Fresh')).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Environments' })).toBeInTheDocument();
    expect(screen.queryByRole('heading', { name: 'Machines' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Add machine' })).not.toBeInTheDocument();
    expect(screen.queryByText('What a scrub keeps')).not.toBeInTheDocument();
  });

  it('says that idle workspaces stay while a disabled runner is disabled', () => {
    renderCoder({
      runner: buildCoderRunner({ status: 'disabled' }),
      environments: [
        buildRunnerEnvironment({ id: 1, key: 'coder-00000001', state: 'idle' }),
        buildRunnerEnvironment({ id: 2, key: 'coder-00000002', state: 'idle' }),
        buildRunnerEnvironment({ id: 3, key: 'coder-00000003', state: 'idle', busy: true, sessionId: 12 }),
      ],
    });

    expect(
      screen.getByText(/2 idle workspaces stay while the runner is disabled\. They keep costing/),
    ).toBeInTheDocument();
  });

  it('agrees the notice with one idle workspace', () => {
    renderCoder({
      runner: buildCoderRunner({ status: 'disabled' }),
      environments: [buildRunnerEnvironment({ id: 1, key: 'coder-00000001', state: 'idle' })],
    });

    expect(
      screen.getByText(/1 idle workspace stays while the runner is disabled\. It keeps costing/),
    ).toBeInTheDocument();
  });

  it('says nothing of idle workspaces while the runner is enabled', () => {
    renderCoder({ environments: [buildRunnerEnvironment({ id: 1, key: 'coder-00000001', state: 'idle' })] });

    expect(screen.queryByText(/stay while the runner is disabled/)).not.toBeInTheDocument();
  });

  it('lists each environment with its state, and offers Revoke, which deletes the workspace', async () => {
    const user = userEvent.setup();
    renderCoder({
      environments: [
        buildRunnerEnvironment({ id: 1, key: 'coder-00000001', state: 'idle' }),
        buildRunnerEnvironment({
          id: 2,
          key: 'coder-00000002',
          state: 'idle',
          busy: true,
          sessionId: 12,
          sessionProjectId: 3,
        }),
        buildRunnerEnvironment({ id: 3, key: 'coder-00000003', state: 'failed', stateReason: 'No systemd' }),
      ],
    });

    const environments = screen.getByRole('table', { name: 'Environments' });
    const rows = within(environments).getAllByRole('row').slice(1);
    expect(within(rows[0]).getByText('Idle')).toBeInTheDocument();
    expect(within(rows[1]).getByText('Busy')).toBeInTheDocument();
    expect(within(rows[1]).getByRole('link', { name: 'Session 12' })).toBeInTheDocument();
    expect(within(rows[2]).getByText('No systemd')).toBeInTheDocument();
    expect(within(environments).queryByRole('button', { name: 'Rebuild' })).not.toBeInTheDocument();
    expect(within(environments).getAllByRole('button', { name: 'Revoke' })).toHaveLength(3);

    await user.click(within(rows[2]).getByRole('button', { name: 'Revoke' }));
    await user.click(
      within(await screen.findByRole('dialog', { name: 'Revoke environment' })).getByRole('button', {
        name: 'Revoke',
      }),
    );
    expect(router.post).toHaveBeenCalledWith('/company/settings/runners/9/machines/3/revoke', {}, expect.anything());
  });

  it('says that revoking the runner deletes its workspaces', async () => {
    const user = userEvent.setup();
    renderCoder();

    await user.click(screen.getByRole('button', { name: 'Revoke' }));

    expect(await screen.findByText(/Its workspaces are deleted\./)).toBeInTheDocument();
  });

  describe('the execution mode of a coder runner', () => {
    const renderCoder = (config: Record<string, unknown>) =>
      render({
        runner: buildCoderRunner({ config }),
        runnerTypes: [buildCoderTypeOption()],
        environments: [],
      });

    it('shows a host runner’s mode, its agent sudo and what host mode guarantees', () => {
      renderCoder({ execution_mode: 'host', host: { agent_sudo: true } });

      expect(screen.getByText('Execution mode')).toBeInTheDocument();
      expect(screen.getByText('Host')).toBeInTheDocument();
      expect(screen.getByText('Agent sudo')).toBeInTheDocument();
      expect(screen.getByText('On')).toBeInTheDocument();
      expect(screen.getByText('The agent runs on the workspace’s machine')).toBeInTheDocument();
    });

    it('shows a container runner’s mode without agent sudo', () => {
      renderCoder({});

      expect(screen.getByText('Execution mode')).toBeInTheDocument();
      expect(screen.getByText('Container')).toBeInTheDocument();
      expect(screen.queryByText('Agent sudo')).not.toBeInTheDocument();
      expect(screen.queryByText('The agent runs on the workspace’s machine')).not.toBeInTheDocument();
    });

    it('shows no mode on a manual runner', () => {
      render();

      expect(screen.queryByText('Execution mode')).not.toBeInTheDocument();
    });
  });
});
