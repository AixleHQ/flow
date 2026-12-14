import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it, vi } from 'vitest';

import {
  buildCoderRunner,
  buildCoderTypeOption,
  buildIntegration,
  buildRunner,
  buildRunnerTypeOption,
} from 'test/factories/runner';
import { visitHeld } from 'test/inertiaVisit';
import { act, renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import type { RunnerPaths } from './runnerConfig';
import { RunnerFormModal } from './RunnerFormModal';

const paths: RunnerPaths = {
  list: '/company/settings/runners',
  runner: (id) => `/company/settings/runners/${id}`,
  disable: (id) => `/company/settings/runners/${id}/disable`,
  enable: (id) => `/company/settings/runners/${id}/enable`,
  revoke: (id) => `/company/settings/runners/${id}/revoke`,
  registrationToken: (id) => `/company/settings/runners/${id}/registration_token`,
  revokeMachine: (id, machineId) => `/company/settings/runners/${id}/machines/${machineId}/revoke`,
};

const renderForm = (runner?: ReturnType<typeof buildRunner>) =>
  renderAuthedPage(
    <RunnerFormModal opened onClose={vi.fn()} runnerTypes={[buildRunnerTypeOption()]} paths={paths} runner={runner} />,
  );

async function pickManual(user: ReturnType<typeof userEvent.setup>) {
  const dialog = await screen.findByRole('dialog', { name: 'New runner' });
  await user.click(within(dialog).getByRole('radio', { name: 'Manual' }));
  await user.click(within(dialog).getByRole('button', { name: 'Next' }));
  return dialog;
}

async function fillLimits(user: ReturnType<typeof userEvent.setup>, dialog: HTMLElement, name = 'gpu-box') {
  await user.click(within(dialog).getByRole('button', { name: 'Next' }));
  await user.type(within(dialog).getByRole('textbox', { name: /^Name/ }), name);
}

const sentRunner = () => (vi.mocked(router.post).mock.calls.at(-1)?.[1] as { runner: Record<string, unknown> }).runner;

describe('RunnerFormModal', () => {
  it('starts from the type cards and renders the manual schema with its defaults, mounts first', async () => {
    const user = userEvent.setup();
    renderForm();

    const dialog = await screen.findByRole('dialog', { name: 'New runner' });
    expect(within(dialog).getByRole('button', { name: 'Next' })).toBeDisabled();
    await pickManual(user);

    const fieldset = within(dialog).getByRole('group', { name: /^Give the agent your toolchain/ });
    expect(within(fieldset).getByText('Extra mounts')).toBeInTheDocument();
    expect(within(fieldset).getByRole('switch', { name: /^Home directory mount/ })).not.toBeChecked();
    expect(within(fieldset).getByRole('switch', { name: /^Keep a workspace volume/ })).toBeChecked();
    expect(within(fieldset).getByRole('radio', { name: 'bridge (default)' })).toBeChecked();
    expect(within(fieldset).getByRole('radio', { name: 'private (default)' })).toBeChecked();
    expect(within(dialog).getByRole('switch', { name: /^Auto-update/ })).toBeChecked();
    expect(within(dialog).queryByRole('textbox', { name: /Reconnect grace/ })).not.toBeInTheDocument();
    expect(within(dialog).getByRole('radio', { name: /Reset \(default\)/ })).toBeChecked();
    expect(within(dialog).getByRole('radio', { name: /^Reuse/ })).not.toBeChecked();
    expect(within(dialog).queryByRole('radio', { name: /^Fresh/ })).not.toBeInTheDocument();
    // The explanation of each policy is behind its info hint, not under the option.
    expect(
      within(dialog).getByRole('img', {
        name: /A reset after every session\. The workspace and cache volumes are wiped/,
      }),
    ).toBeInTheDocument();
    expect(within(dialog).queryByText(/A reset after every session/)).not.toBeInTheDocument();
    expect(within(dialog).getByText(/the next session on a machine may belong to another project/)).toBeInTheDocument();
  });

  it('keeps a field’s explanation behind its info hint and the disabled reason in view', async () => {
    const user = userEvent.setup();
    renderForm();
    const dialog = await pickManual(user);

    const hint = within(dialog).getByRole('img', { name: /host gives the agent the machine’s network/ });
    expect(within(dialog).queryByText(/host gives the agent the machine’s network/)).not.toBeInTheDocument();
    await user.hover(hint);
    expect(await screen.findByRole('tooltip')).toHaveTextContent('host gives the agent the machine’s network');

    expect(within(dialog).getByText('Turn on Allow privileged mounts first.')).toBeInTheDocument();
    // The long description of Writable host mounts is behind its hint; the checkboxes stay in view.
    expect(within(dialog).queryByText(/The agent can write to these paths on the machine/)).not.toBeInTheDocument();
    expect(
      within(dialog).getByRole('img', { name: /The agent can write to these paths on the machine/ }),
    ).toBeInTheDocument();
    expect(within(dialog).getByText('No writable host mounts.')).toBeInTheDocument();
    expect(within(dialog).getByText('Default: bridge.')).toBeInTheDocument();
  });

  it('sends only the keys the user set, with their §2.7 names', async () => {
    const user = userEvent.setup();
    renderForm();
    const dialog = await pickManual(user);

    const network = within(dialog).getByRole('radiogroup', { name: /^Network/ });
    await user.click(within(network).getByRole('radio', { name: 'host' }));
    await user.click(within(dialog).getByRole('switch', { name: /^Auto-update/ }));
    expect(within(dialog).getByRole('button', { name: 'Use the default for Network' })).toBeInTheDocument();

    await fillLimits(user, dialog);
    const concurrency = within(dialog).getByRole('textbox', { name: /Max concurrency/ });
    await user.clear(concurrency);
    await user.type(concurrency, '3');
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/settings/runners',
      {
        runner: {
          name: 'gpu-box',
          runner_type: 'manual',
          max_concurrency: 3,
          max_environments: null,
          config: { container: { network: 'host' }, auto_update: false },
        },
      },
      expect.objectContaining({ preserveState: true }),
    );
  });

  it('asks for an acknowledgement of each writable host mount and sends it by target', async () => {
    const user = userEvent.setup();
    renderForm();
    const dialog = await pickManual(user);

    await user.click(within(dialog).getByRole('button', { name: 'Add to Extra mounts' }));
    await user.type(within(dialog).getByRole('textbox', { name: 'Extra mounts 1: Source' }), '/srv/data');
    await user.type(within(dialog).getByRole('textbox', { name: 'Extra mounts 1: Target' }), '/data');
    await user.click(within(dialog).getByRole('checkbox', { name: 'Extra mounts 1: Writable' }));

    const acknowledgement = within(dialog).getByRole('checkbox', {
      name: 'I understand the agent can write to /data on this machine',
    });
    expect(acknowledgement).not.toBeChecked();

    await fillLimits(user, dialog);
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(router.post).not.toHaveBeenCalled();
    expect(await within(dialog).findByText('Acknowledge every writable host mount: /data')).toBeInTheDocument();

    await user.click(
      within(dialog).getByRole('checkbox', { name: 'I understand the agent can write to /data on this machine' }),
    );
    await user.click(within(dialog).getByRole('button', { name: 'Next' }));
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(sentRunner().config).toEqual({
      container: {
        extra_mounts: [{ source: '/srv/data', target: '/data', writable: true }],
        acknowledged_writable_mounts: ['/data'],
      },
    });
  });

  it('offers the Docker socket only with privileged mounts allowed, and warns about it', async () => {
    const user = userEvent.setup();
    renderForm();
    const dialog = await pickManual(user);

    const socket = () => within(dialog).getByRole('switch', { name: /^Mount the Docker socket/ });
    expect(socket()).toBeDisabled();

    await user.click(within(dialog).getByRole('switch', { name: /^Allow privileged mounts/ }));
    expect(socket()).toBeEnabled();
    await user.click(socket());
    expect(within(dialog).getByText(/gives the agent root on this machine/)).toBeInTheDocument();

    await user.click(within(dialog).getByRole('switch', { name: /^Allow privileged mounts/ }));
    expect(socket()).not.toBeChecked();
    expect(socket()).toBeDisabled();
  });

  it('shows the server’s errors at their fields, and the rest above the form', async () => {
    vi.mocked(router.post).mockImplementationOnce((...args: unknown[]) => {
      const options = args[2] as { onError?: (errors: Record<string, unknown>) => void };
      options.onError?.({
        name: ['has already been taken'],
        maxConcurrency: ['must be greater than 0'],
        config: ['container.network must be one of bridge, host', 'bogus is not a supported config key'],
      });
    });
    const user = userEvent.setup();
    renderForm();
    const dialog = await pickManual(user);
    await fillLimits(user, dialog);
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    // The first step with an error is the configuration.
    expect(await within(dialog).findByText('container.network must be one of bridge, host')).toBeInTheDocument();
    expect(within(dialog).getByText('bogus is not a supported config key')).toBeInTheDocument();

    await user.click(within(dialog).getByRole('button', { name: 'Next' }));
    expect(within(dialog).getByText('has already been taken')).toBeInTheDocument();
    expect(within(dialog).getByText('must be greater than 0')).toBeInTheDocument();
  });

  it('does not ask to discard while a create is in flight, and asks again once it is refused', async () => {
    let options: { onError?: (errors: Record<string, unknown>) => void; onFinish?: () => void } = {};
    vi.mocked(router.post).mockImplementationOnce((...args: unknown[]) => {
      options = args[2] as typeof options;
    });
    const user = userEvent.setup();
    renderForm();
    const dialog = await pickManual(user);
    await fillLimits(user, dialog);

    expect(visitHeld('/company/settings/runners/1')).toBe(true);
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));
    expect(visitHeld('/company/settings/runners/1')).toBe(false);

    act(() => {
      options.onError?.({ name: ['has already been taken'] });
      options.onFinish?.();
    });
    expect(visitHeld('/company/settings/runners/1')).toBe(true);
  });

  it('edits a runner without the type step, keeping its config and never sending its type', async () => {
    const user = userEvent.setup();
    const runner = buildRunner({ id: 4, name: 'build-box', reusePolicy: 'reset', config: { auto_update: false } });
    renderForm(runner);

    const dialog = await screen.findByRole('dialog', { name: 'Edit build-box' });
    expect(within(dialog).queryByRole('radio', { name: 'Manual' })).not.toBeInTheDocument();
    expect(within(dialog).getByRole('switch', { name: /^Auto-update/ })).not.toBeChecked();

    await user.click(within(dialog).getByRole('button', { name: 'Next' }));
    await user.click(within(dialog).getByRole('button', { name: 'Save runner' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/settings/runners/4',
      {
        runner: {
          name: 'build-box',
          max_concurrency: 2,
          max_environments: null,
          reuse_policy: 'reset',
          config: { auto_update: false },
        },
      },
      expect.anything(),
    );
  });

  it('explains the one value a kubernetes runner has', async () => {
    renderAuthedPage(
      <RunnerFormModal
        opened
        onClose={vi.fn()}
        runnerTypes={[
          buildRunnerTypeOption({ runnerType: 'kubernetes', configSchema: { type: 'object', properties: {} } }),
        ]}
        paths={paths}
        runner={buildRunner({ id: 6, name: 'cluster', runnerType: 'kubernetes', reusePolicy: 'fresh' })}
      />,
    );

    const dialog = await screen.findByRole('dialog', { name: 'Edit cluster' });
    expect(within(dialog).getByRole('radio', { name: /^Fresh/ })).toBeChecked();
    expect(within(dialog).getByRole('img', { name: 'A new pod for every session.' })).toBeInTheDocument();
  });
});

describe('RunnerFormModal for a coder runner', () => {
  const integrations = [
    buildIntegration({ id: 7, name: 'Coder (svc)', host: 'coder.example.com', machinePrefix: 'svc-runner' }),
    buildIntegration({
      id: 8,
      name: 'Coder (shared)',
      host: 'coder.example.com',
      machinePrefix: 'shared-runner',
      companyWide: true,
    }),
  ];

  const renderCoder = (props: { integrations?: typeof integrations; runner?: ReturnType<typeof buildRunner> } = {}) =>
    renderAuthedPage(
      <RunnerFormModal
        opened
        onClose={vi.fn()}
        runnerTypes={[buildRunnerTypeOption(), buildCoderTypeOption()]}
        paths={paths}
        integrations={props.integrations ?? integrations}
        runner={props.runner}
      />,
    );

  async function pickCoder(user: ReturnType<typeof userEvent.setup>) {
    const dialog = await screen.findByRole('dialog', { name: 'New runner' });
    await user.click(within(dialog).getByRole('radio', { name: 'Coder' }));
    await user.click(within(dialog).getByRole('button', { name: 'Next' }));
    return dialog;
  }

  it('offers the integrations, the container options and the three policies with the cost line, reset by default', async () => {
    const user = userEvent.setup();
    renderCoder();
    const dialog = await pickCoder(user);

    expect(within(dialog).getByRole('combobox', { name: /^Coder integration/ })).toBeInTheDocument();
    expect(within(dialog).getByRole('group', { name: /^Give the agent your toolchain/ })).toBeInTheDocument();
    expect(within(dialog).getByRole('radio', { name: /Reset \(default\)/ })).toBeChecked();
    expect(within(dialog).getByRole('radio', { name: /^Reuse/ })).not.toBeChecked();
    expect(within(dialog).getByRole('radio', { name: /^Fresh/ })).not.toBeChecked();
    expect(
      within(dialog).getByText(/counts against the integration’s quota and cost until it is revoked/),
    ).toBeInTheDocument();
    expect(within(dialog).getByRole('img', { name: /Reset is not a wipe of the virtual machine/ })).toBeInTheDocument();
    // What editing the policy deletes is in view; the hint does not repeat it.
    expect(
      within(dialog).getByText(
        'Changing the policy deletes the runner’s idle workspaces: the next session builds a new one.',
      ),
    ).toBeInTheDocument();
    expect(
      within(dialog).queryByRole('img', { name: /Changing the policy deletes the runner’s idle workspaces/ }),
    ).not.toBeInTheDocument();
    expect(
      within(dialog).getByRole('img', { name: /pool and quota are shared with whatever else uses it/ }),
    ).toBeInTheDocument();
    expect(
      within(dialog).getByRole('img', { name: /Workspaces come from the integration’s default template/ }),
    ).toBeInTheDocument();
    expect(within(dialog).queryByText('What a scrub keeps')).not.toBeInTheDocument();
  });

  it('sends the policy a person chose for a new coder runner', async () => {
    const user = userEvent.setup();
    renderCoder();
    const dialog = await pickCoder(user);

    await user.click(within(dialog).getByRole('combobox', { name: /^Coder integration/ }));
    await user.click(
      await screen.findByRole('option', { name: 'Coder (shared) · shared-runner (coder.example.com), company-wide' }),
    );
    await user.click(within(dialog).getByRole('radio', { name: /^Reuse/ }));
    await fillLimits(user, dialog, 'cloud');
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(sentRunner()).toMatchObject({ runner_type: 'coder', reuse_policy: 'reuse' });
  });

  it('requires an integration, then sends its id with the runner and no reuse policy', async () => {
    const user = userEvent.setup();
    renderCoder();
    const dialog = await pickCoder(user);

    await fillLimits(user, dialog, 'cloud');
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));
    expect(router.post).not.toHaveBeenCalled();
    expect(await within(dialog).findByText('Choose a Coder integration')).toBeInTheDocument();

    await user.click(within(dialog).getByRole('combobox', { name: /^Coder integration/ }));
    await user.click(
      await screen.findByRole('option', { name: 'Coder (shared) · shared-runner (coder.example.com), company-wide' }),
    );
    await user.click(within(dialog).getByRole('button', { name: 'Next' }));
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(sentRunner()).toEqual({
      name: 'cloud',
      runner_type: 'coder',
      integration_id: 8,
      max_concurrency: 1,
      max_environments: null,
      config: {},
    });
  });

  it('tells integrations of one name apart by their machine prefix, and says when an older one has none', async () => {
    const user = userEvent.setup();
    renderCoder({
      integrations: [
        buildIntegration({ id: 7, name: 'Coder', host: 'coder.example.com', machinePrefix: 'qa-test-project-runner' }),
        buildIntegration({ id: 8, name: 'Coder', host: 'coder.example.com', machinePrefix: 'other-runner' }),
        buildIntegration({ id: 9, name: 'Coder', host: 'coder.example.com', machinePrefix: null }),
      ],
    });
    const dialog = await pickCoder(user);

    await user.click(within(dialog).getByRole('combobox', { name: /^Coder integration/ }));
    const labels = (await screen.findAllByRole('option')).map((option) => option.textContent);
    expect(labels).toEqual([
      'Coder · qa-test-project-runner (coder.example.com)',
      'Coder · other-runner (coder.example.com)',
      'Coder · no prefix (coder.example.com)',
    ]);
    expect(new Set(labels).size).toBe(labels.length);
  });

  it('chooses the only integration there is', async () => {
    const user = userEvent.setup();
    renderCoder({ integrations: [integrations[0]] });
    const dialog = await pickCoder(user);

    expect(within(dialog).getByRole('combobox', { name: /^Coder integration/ })).toHaveDisplayValue(
      'Coder (svc) · svc-runner (coder.example.com)',
    );
    await fillLimits(user, dialog, 'cloud');
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(sentRunner().integration_id).toBe(7);
  });

  it('is not offered without an integration to choose, and says what it needs', async () => {
    renderCoder({ integrations: [] });

    const dialog = await screen.findByRole('dialog', { name: 'New runner' });
    expect(within(dialog).getByRole('radio', { name: 'Manual' })).toBeInTheDocument();
    expect(within(dialog).queryByRole('radio', { name: 'Coder' })).not.toBeInTheDocument();
    expect(within(dialog).getByText(/Coder runners need an active Coder integration/)).toBeInTheDocument();
  });

  it('shows the server’s errors at the integration and the config fields', async () => {
    vi.mocked(router.post).mockImplementationOnce((...args: unknown[]) => {
      const options = args[2] as { onError?: (errors: Record<string, unknown>) => void };
      options.onError?.({
        integration: ['must be company-wide'],
        config: ['container.network must be one of bridge, host'],
      });
    });
    const user = userEvent.setup();
    renderCoder({ integrations: [integrations[0]] });
    const dialog = await pickCoder(user);
    await fillLimits(user, dialog, 'cloud');
    await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

    expect(await within(dialog).findByText('must be company-wide')).toBeInTheDocument();
    expect(within(dialog).getByText('container.network must be one of bridge, host')).toBeInTheDocument();
  });

  it('shows the integration of an existing runner read-only, and never sends it or its type', async () => {
    const user = userEvent.setup();
    renderCoder({ runner: buildCoderRunner({ id: 9, name: 'cloud-farm' }) });

    const dialog = await screen.findByRole('dialog', { name: 'Edit cloud-farm' });
    const field = within(dialog).getByRole('textbox', { name: /^Coder integration/ });
    expect(field).toHaveValue('Coder (svc)');
    expect(field).toHaveAttribute('readonly');
    expect(within(dialog).queryByRole('option')).not.toBeInTheDocument();

    await user.click(within(dialog).getByRole('button', { name: 'Next' }));
    await user.click(within(dialog).getByRole('button', { name: 'Save runner' }));

    const sent = (vi.mocked(router.patch).mock.calls.at(-1)?.[1] as { runner: Record<string, unknown> }).runner;
    expect(sent).not.toHaveProperty('integration_id');
    expect(sent).not.toHaveProperty('runner_type');
    expect(sent.reuse_policy).toBe('fresh');
  });

  describe('host mode', () => {
    const renderWithFlag = (flag: boolean, runner?: ReturnType<typeof buildRunner>) =>
      renderAuthedPage(
        <RunnerFormModal
          opened
          onClose={vi.fn()}
          runnerTypes={[buildRunnerTypeOption(), buildCoderTypeOption()]}
          paths={paths}
          integrations={integrations}
          runner={runner}
        />,
        { props: { features: { externalRunners: true, externalRunnersHost: flag } } },
      );

    async function pickCoderDialog(user: ReturnType<typeof userEvent.setup>) {
      const dialog = await screen.findByRole('dialog', { name: 'New runner' });
      await user.click(within(dialog).getByRole('radio', { name: 'Coder' }));
      await user.click(within(dialog).getByRole('button', { name: 'Next' }));
      return dialog;
    }

    it('offers no host option and no host key with the flag off', async () => {
      const user = userEvent.setup();
      renderWithFlag(false);
      const dialog = await pickCoderDialog(user);

      expect(within(dialog).queryByRole('radio', { name: /^Host/ })).not.toBeInTheDocument();
      expect(within(dialog).queryByText('Execution mode')).not.toBeInTheDocument();
      expect(within(dialog).queryByRole('switch', { name: /Agent sudo/ })).not.toBeInTheDocument();
      expect(within(dialog).queryByRole('group', { name: /^Host/ })).not.toBeInTheDocument();
      expect(within(dialog).getByRole('group', { name: /^Give the agent your toolchain/ })).toBeInTheDocument();
    });

    it('offers container by default and host with the flag on', async () => {
      const user = userEvent.setup();
      renderWithFlag(true);
      const dialog = await pickCoderDialog(user);

      expect(within(dialog).getByRole('radio', { name: 'Container (default)' })).toBeChecked();
      expect(within(dialog).getByRole('radio', { name: 'Host' })).not.toBeChecked();
      expect(within(dialog).queryByRole('switch', { name: /Agent sudo/ })).not.toBeInTheDocument();
      expect(within(dialog).queryByText('What host mode guarantees')).not.toBeInTheDocument();
    });

    it('hides the container options in host mode, keeps the image override and shows agent sudo and the guarantee', async () => {
      const user = userEvent.setup();
      renderWithFlag(true);
      const dialog = await pickCoderDialog(user);

      await user.click(within(dialog).getByRole('radio', { name: 'Host' }));

      expect(within(dialog).queryByRole('group', { name: /^Give the agent your toolchain/ })).not.toBeInTheDocument();
      expect(within(dialog).queryByRole('radio', { name: /^bridge/ })).not.toBeInTheDocument();
      expect(within(dialog).getByRole('group', { name: /^Support container/ })).toBeInTheDocument();
      expect(within(dialog).getByRole('textbox', { name: /^Image override/ })).toBeInTheDocument();
      expect(within(dialog).getByRole('switch', { name: /Agent sudo/ })).not.toBeChecked();
      expect(within(dialog).getByText('What host mode guarantees')).toBeInTheDocument();
      expect(within(dialog).getByText(/can take the runner’s credential and see later sessions/)).toBeInTheDocument();
      expect(
        within(dialog).getByText(/bare docker run, and changes made through sudo, survive a scrub/),
      ).toBeInTheDocument();
      expect(within(dialog).getByText('Fresh deletes the workspace.')).toBeInTheDocument();
    });

    it('sends the mode and agent sudo, and drops the container options but the image override', async () => {
      const user = userEvent.setup();
      renderWithFlag(true);
      const dialog = await pickCoderDialog(user);

      await user.type(within(dialog).getByRole('textbox', { name: /^Image override/ }), 'ghcr.io/acme/agent:1');
      await user.click(within(dialog).getByRole('radio', { name: /^host$/ }));
      await user.click(within(dialog).getByRole('radio', { name: 'Host' }));
      await user.click(within(dialog).getByRole('switch', { name: /Agent sudo/ }));
      await user.click(within(dialog).getByRole('combobox', { name: /^Coder integration/ }));
      await user.click(await screen.findByRole('option', { name: /Coder \(svc\)/ }));
      await fillLimits(user, dialog, 'host-box');
      await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

      expect(sentRunner().config).toEqual({
        execution_mode: 'host',
        host: { agent_sudo: true },
        container: { image_override: 'ghcr.io/acme/agent:1' },
      });
    });

    it('sends neither host key when the person goes back to container', async () => {
      const user = userEvent.setup();
      renderWithFlag(true);
      const dialog = await pickCoderDialog(user);

      await user.click(within(dialog).getByRole('radio', { name: 'Host' }));
      await user.click(within(dialog).getByRole('switch', { name: /Agent sudo/ }));
      await user.click(within(dialog).getByRole('radio', { name: 'Container (default)' }));
      await user.click(within(dialog).getByRole('combobox', { name: /^Coder integration/ }));
      await user.click(await screen.findByRole('option', { name: /Coder \(svc\)/ }));
      await fillLimits(user, dialog, 'box');
      await user.click(within(dialog).getByRole('button', { name: 'Create runner' }));

      expect(sentRunner().config).toEqual({});
    });

    it('shows the mode of an existing host runner read-only, with the container options hidden', async () => {
      renderWithFlag(false, buildCoderRunner({ config: { execution_mode: 'host', host: { agent_sudo: true } } }));

      const dialog = await screen.findByRole('dialog', { name: 'Edit cloud-farm' });
      const field = within(dialog).getByRole('textbox', { name: /^Execution mode/ });
      expect(field).toHaveValue('Host');
      expect(field).toHaveAttribute('readonly');
      expect(within(dialog).getByText(/To switch the mode, create a new runner/)).toBeInTheDocument();
      expect(within(dialog).queryByRole('radio', { name: 'Host' })).not.toBeInTheDocument();
      expect(within(dialog).getByRole('switch', { name: /Agent sudo/ })).toBeChecked();
      expect(within(dialog).queryByRole('group', { name: /^Give the agent your toolchain/ })).not.toBeInTheDocument();
    });

    it('shows the mode of an existing container runner read-only when the flag is on', async () => {
      renderWithFlag(true, buildCoderRunner());

      const dialog = await screen.findByRole('dialog', { name: 'Edit cloud-farm' });
      expect(within(dialog).getByRole('textbox', { name: /^Execution mode/ })).toHaveValue('Container');
      expect(within(dialog).queryByRole('radio', { name: 'Host' })).not.toBeInTheDocument();
      expect(within(dialog).queryByRole('switch', { name: /Agent sudo/ })).not.toBeInTheDocument();
    });
  });
});
