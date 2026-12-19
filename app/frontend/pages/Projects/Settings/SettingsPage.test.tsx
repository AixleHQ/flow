import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import { describe, expect, it, vi } from 'vitest';

import { buildBoardField } from 'test/factories/boardField';
import { visitHeld } from 'test/inertiaVisit';
import { act, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import SettingsPage from './SettingsPage';

const project = {
  id: 7,
  name: 'Gateway Service',
  description: 'Edge routing layer',
  slug: 'gateway-service',
  state: 'active',
  preferredArtifactsLanguage: 'en',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-02T00:00:00Z',
  ownerName: 'Dana Owner',
  ownerEmail: 'dana@example.com',
  canDelete: true,
};

const concurrency = {
  maxSessions: null,
  default: 4,
  companyLimit: null,
  available: null,
  allocations: [],
  canManage: true,
};

describe('Projects/Settings/SettingsPage', () => {
  it('shows a self-hosted project no worker number, and never submits one', async () => {
    renderAuthedPage(<SettingsPage />, {
      props: { project, concurrency: { ...concurrency, default: null, billed: false } },
    });

    expect(screen.queryByLabelText('Reserved workers')).not.toBeInTheDocument();

    await userEvent.type(screen.getByLabelText('Project Name'), ' 2');
    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      expect.not.objectContaining({ concurrency: expect.anything() }),
      expect.anything(),
    );
  });

  it('shows a trialing company its one worker, with nothing to reserve', () => {
    renderAuthedPage(<SettingsPage />, {
      props: {
        project,
        concurrency: { ...concurrency, companyLimit: 5, available: 5, trialWorkers: 1, canManage: false },
      },
    });

    expect(screen.queryByLabelText('Reserved workers')).not.toBeInTheDocument();
    expect(screen.getByText(/one worker until a card is added/)).toBeInTheDocument();
    expect(screen.queryByText(/is unreserved/)).not.toBeInTheDocument();
  });

  it('says the company’s reservations are paused, counting this project’s own', () => {
    renderAuthedPage(<SettingsPage />, {
      props: {
        project,
        concurrency: {
          ...concurrency,
          maxSessions: 6,
          companyLimit: 4,
          available: 0,
          reservationsPaused: true,
          reservedByAll: 6,
          effectiveLimit: 4,
        },
      },
    });

    expect(screen.getByRole('alert')).toHaveTextContent(
      'Projects reserve 6 workers, more than the company’s 4 workers',
    );
    expect(screen.queryByText(/is unreserved/)).not.toBeInTheDocument();
  });

  describe('where guaranteed and max are set apart', () => {
    const split = {
      ...concurrency,
      split: true,
      defaultCap: 8,
      guaranteedSessions: null,
      maxSessions: null,
      companyLimit: 8,
      available: 6,
    };

    it('shows the priority, guarantee and maximum a company admin set on the Workers page, with nothing to change', async () => {
      renderAuthedPage(<SettingsPage />, {
        props: { project, concurrency: { ...split, guaranteedSessions: 2, workerPriority: 'high' } },
      });

      expect(screen.queryByLabelText('Reserved workers')).not.toBeInTheDocument();
      const card = screen.getByRole('region', { name: 'How this project gets workers' });
      expect(within(card).getByText('High')).toBeInTheDocument();
      expect(within(card).getByText('2')).toBeInTheDocument();
      expect(within(card).getByText('All of the company’s workers')).toBeInTheDocument();
      expect(within(card).getByRole('link', { name: 'Open the Workers page →' })).toHaveAttribute(
        'href',
        '/company/workers',
      );
      expect(within(card).queryByRole('textbox')).not.toBeInTheDocument();

      await userEvent.type(screen.getByLabelText('Project Name'), ' 2');
      await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

      const [, body] = vi.mocked(router.patch).mock.calls.at(-1)!;
      expect(body).not.toHaveProperty('concurrency');
      expect(body).not.toHaveProperty('project.queueOrder');
    });

    it('without a company limit shows what an empty maximum means, and that priority and guarantees do nothing', () => {
      renderAuthedPage(<SettingsPage />, {
        props: {
          project,
          concurrency: {
            ...split,
            companyLimit: null,
            available: null,
            effectiveLimit: null,
            defaultCap: 4,
            guaranteedSessions: 20,
          },
        },
      });

      const card = screen.getByRole('region', { name: 'How this project gets workers' });
      expect(within(card).getByText('4')).toBeInTheDocument();
      expect(within(card).queryByText('All of the company’s workers')).not.toBeInTheDocument();
      expect(
        within(card).getByText(/no worker limit, so priority and guaranteed workers have no effect/),
      ).toBeInTheDocument();
    });

    it('UC-4.12: a writer sets the order the project’s sessions get its workers in', async () => {
      renderAuthedPage(<SettingsPage />, {
        props: {
          project,
          concurrency: { ...split, queueOrder: 'arrival', canSetQueueOrder: true, overdueMinutes: 60 },
        },
      });

      const card = screen.getByRole('region', { name: 'Queue order' });
      expect(within(card).getByRole('radio', { name: 'Order of arrival' })).toBeChecked();
      expect(
        within(card).getByText(/Always ahead of the order: .* any session waiting longer than 60 minutes\./),
      ).toBeInTheDocument();
      expect(within(card).getByRole('button', { name: 'Save' })).toBeDisabled();

      await userEvent.click(within(card).getByRole('radio', { name: 'Task priority first' }));
      await userEvent.click(within(card).getByRole('button', { name: 'Save' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/settings',
        { project: { queueOrder: 'task_priority' } },
        expect.anything(),
      );
    });

    it('UC-4.12: a viewer sees the order without changing it', () => {
      renderAuthedPage(<SettingsPage />, {
        props: { project, concurrency: { ...split, queueOrder: 'oldest_work', canSetQueueOrder: false } },
      });

      const card = screen.getByRole('region', { name: 'Queue order' });
      expect(within(card).getByRole('radio', { name: 'Oldest work first' })).toBeChecked();
      expect(within(card).getByRole('radio', { name: 'Task priority first' })).toBeDisabled();
      expect(within(card).queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
    });

    it('offers the queue order during the free trial too', () => {
      renderAuthedPage(<SettingsPage />, {
        props: { project, concurrency: { ...split, trialWorkers: 1, queueOrder: 'arrival', canSetQueueOrder: true } },
      });

      expect(screen.getByRole('radio', { name: 'Task priority first' })).toBeEnabled();
      expect(screen.getByText('The free trial runs one worker until a card is added.')).toBeInTheDocument();
    });
  });

  it('renders the page title and section headings', () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    expect(screen.getByText('Project Settings')).toBeInTheDocument();
    expect(screen.getByText('General')).toBeInTheDocument();
    expect(screen.getByText('Details')).toBeInTheDocument();
    expect(screen.getByText('Danger Zone')).toBeInTheDocument();
  });

  it("shows the project's task fields, editable by a writer and read-only for a viewer", () => {
    const boardFields = [buildBoardField({ id: 1, key: 'start_date', label: 'Start date', fieldType: 'date' })];
    const { unmount } = renderAuthedPage(<SettingsPage />, { props: { project, concurrency, boardFields } });

    expect(
      within(screen.getByRole('region', { name: 'Task fields' })).getByRole('textbox', { name: 'Field label' }),
    ).toHaveValue('Start date');
    unmount();

    renderAuthedPage(<SettingsPage />, {
      props: { project, concurrency, boardFields, projectPermissions: { canExecute: false, canManage: false } },
    });

    const card = screen.getByRole('region', { name: 'Task fields' });
    expect(within(card).getByText('Start date')).toBeInTheDocument();
    expect(within(card).queryByRole('textbox')).not.toBeInTheDocument();
  });

  it('renders the Details card with status, slug, owner, and created date', () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    expect(screen.getByText('Active')).toBeInTheDocument();
    expect(screen.getByText('gateway-service')).toBeInTheDocument();
    expect(screen.getByText('Dana Owner')).toBeInTheDocument();
    expect(screen.getByText('dana@example.com')).toBeInTheDocument();
    expect(screen.getByText('January 1, 2026')).toBeInTheDocument();
  });

  it('renders the existing description and selected language in the General form', () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    expect(screen.getByLabelText('Project Name')).toHaveValue('Gateway Service');
    expect(screen.getByLabelText('Description')).toHaveValue('Edge routing layer');
    expect(screen.getByDisplayValue('English')).toBeInTheDocument();
  });

  it('asks before leaving with unsaved edits, and stays on Keep editing', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });
    expect(visitHeld('/company/projects')).toBe(false);

    await userEvent.type(screen.getByLabelText('Project Name'), ' 2');
    expect(visitHeld('/company/projects')).toBe(true);

    const question = await screen.findByRole('dialog', { name: 'Save your changes?' });
    await userEvent.click(within(question).getByRole('button', { name: 'Keep editing' }));

    expect(router.visit).not.toHaveBeenCalled();
    expect(screen.getByLabelText('Project Name')).toHaveValue('Gateway Service 2');
  });

  it('saves from the leave question, then goes', async () => {
    vi.mocked(router.patch).mockImplementationOnce((_url, _data, options) => {
      options?.onSuccess?.({} as never);
      options?.onFinish?.({} as never);
    });
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.type(screen.getByLabelText('Project Name'), ' 2');
    visitHeld('/company/projects');
    const question = await screen.findByRole('dialog', { name: 'Save your changes?' });
    await userEvent.click(within(question).getByRole('button', { name: 'Save' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      expect.objectContaining({ project: expect.objectContaining({ name: 'Gateway Service 2' }) }),
      expect.anything(),
    );
    await waitFor(() =>
      expect(router.visit).toHaveBeenCalledWith(
        new URL('/company/projects', window.location.origin).href,
        expect.anything(),
      ),
    );
  });

  it('disables Save until the form is edited, then submits a patch with the trimmed values', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const save = screen.getByRole('button', { name: 'Save Changes' });
    expect(save).toBeDisabled();

    const nameInput = screen.getByLabelText('Project Name');
    await userEvent.clear(nameInput);
    await userEvent.type(nameInput, 'Renamed Gateway');

    expect(save).toBeEnabled();
    await userEvent.click(save);

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      expect.objectContaining({
        project: expect.objectContaining({
          name: 'Renamed Gateway',
          preferredArtifactsLanguage: 'en',
        }),
      }),
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('keeps Save disabled when the name is cleared to whitespace only', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const nameInput = screen.getByLabelText('Project Name');
    await userEvent.clear(nameInput);
    await userEvent.type(nameInput, '   ');

    expect(screen.getByRole('button', { name: 'Save Changes' })).toBeDisabled();
    expect(router.patch).not.toHaveBeenCalled();
  });

  it('submits the chosen artifacts language after picking a new option', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('combobox'));
    await userEvent.click(await screen.findByText('German'));

    const save = screen.getByRole('button', { name: 'Save Changes' });
    await waitFor(() => expect(save).toBeEnabled());
    await userEvent.click(save);

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      expect.objectContaining({
        project: expect.objectContaining({ preferredArtifactsLanguage: 'de' }),
      }),
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('trims surrounding whitespace from the description before submitting', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const description = screen.getByLabelText('Description');
    await userEvent.clear(description);
    await userEvent.type(description, '  padded description  ');

    const save = screen.getByRole('button', { name: 'Save Changes' });
    await waitFor(() => expect(save).toBeEnabled());
    await userEvent.click(save);

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      expect.objectContaining({
        project: expect.objectContaining({ description: 'padded description' }),
      }),
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('shows a success notification and the Saved chip when the settings patch resolves', async () => {
    const showSpy = vi.spyOn(notifications, 'show').mockImplementation(() => '');
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const nameInput = screen.getByLabelText('Project Name');
    await userEvent.clear(nameInput);
    await userEvent.type(nameInput, 'Renamed Gateway');
    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    const options = (router.patch as ReturnType<typeof vi.fn>).mock.calls[0][2];
    act(() => options.onSuccess?.());

    expect(showSpy).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Project settings saved', color: 'green' }),
    );
    expect(screen.getByText('Saved')).toBeInTheDocument();
  });

  it('hides the Saved chip when the form is edited after a successful save', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const nameInput = screen.getByLabelText('Project Name');
    await userEvent.clear(nameInput);
    await userEvent.type(nameInput, 'Renamed Gateway');
    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    const options = (router.patch as ReturnType<typeof vi.fn>).mock.calls[0][2];
    act(() => options.onSuccess?.());

    expect(screen.getByText('Saved')).toBeInTheDocument();

    const descriptionInput = screen.getByLabelText('Description');
    await userEvent.clear(descriptionInput);
    await userEvent.type(descriptionInput, 'New description');

    expect(screen.queryByText('Saved')).not.toBeInTheDocument();
  });

  it('shows an error notification when the settings patch fails', async () => {
    const showSpy = vi.spyOn(notifications, 'show').mockImplementation(() => '');
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const nameInput = screen.getByLabelText('Project Name');
    await userEvent.clear(nameInput);
    await userEvent.type(nameInput, 'Renamed Gateway');
    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    const options = (router.patch as ReturnType<typeof vi.fn>).mock.calls[0][2];
    act(() => options.onError?.());

    expect(showSpy).toHaveBeenCalledWith(expect.objectContaining({ message: 'Failed to save settings', color: 'red' }));
  });

  it('opens a confirmation modal when Archive is clicked in the Danger Zone', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Archive' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText(/will be hidden from the sidebar/i)).toBeInTheDocument();
  });

  it('submits a patch that archives the project after confirming the Archive modal', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Archive' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Archive' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      expect.objectContaining({ project: { state: 'archived' } }),
      expect.objectContaining({ onSuccess: expect.any(Function) }),
    );
  });

  it('notifies and returns to the projects list after the archive patch succeeds', async () => {
    const showSpy = vi.spyOn(notifications, 'show').mockImplementation(() => '');
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Archive' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Archive' }));

    const options = (router.patch as ReturnType<typeof vi.fn>).mock.calls[0][2];
    act(() => options.onSuccess?.());

    expect(showSpy).toHaveBeenCalledWith(expect.objectContaining({ message: 'Project archived', color: 'red' }));
    expect(router.visit).toHaveBeenCalledWith('/company/projects');
  });

  it('shows an error notification and stays put when the archive patch fails', async () => {
    const showSpy = vi.spyOn(notifications, 'show').mockImplementation(() => '');
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Archive' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Archive' }));

    const options = (router.patch as ReturnType<typeof vi.fn>).mock.calls[0][2];
    act(() => options.onError?.());

    expect(showSpy).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Failed to archive project', color: 'red' }),
    );
    expect(router.visit).not.toHaveBeenCalled();
  });

  it('opens a confirmation modal when Delete is clicked in the Danger Zone', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Delete' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('button', { name: 'Delete project' })).toBeDisabled();
  });

  it('issues a delete request after confirming the Delete modal', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Delete' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.type(within(dialog).getByLabelText('Project name'), 'Gateway Service');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Delete project' }));

    expect(router.delete).toHaveBeenCalledWith(
      '/company/projects/7',
      expect.objectContaining({ onSuccess: expect.any(Function) }),
    );
  });

  it('notifies and returns to the projects list after the delete succeeds', async () => {
    const showSpy = vi.spyOn(notifications, 'show').mockImplementation(() => '');
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Delete' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.type(within(dialog).getByLabelText('Project name'), 'Gateway Service');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Delete project' }));

    const options = (router.delete as ReturnType<typeof vi.fn>).mock.calls[0][1];
    act(() => options.onSuccess?.());

    expect(showSpy).toHaveBeenCalledWith(expect.objectContaining({ message: 'Project deleted', color: 'red' }));
    expect(router.visit).toHaveBeenCalledWith('/company/projects');
  });

  it('shows an error notification and stays put when the delete fails', async () => {
    const showSpy = vi.spyOn(notifications, 'show').mockImplementation(() => '');
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    await userEvent.click(screen.getByRole('button', { name: 'Delete' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.type(within(dialog).getByLabelText('Project name'), 'Gateway Service');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Delete project' }));

    const options = (router.delete as ReturnType<typeof vi.fn>).mock.calls[0][1];
    act(() => options.onError?.());

    expect(showSpy).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Failed to delete project', color: 'red' }),
    );
    expect(router.visit).not.toHaveBeenCalled();
  });

  it('hides the Delete control when the user cannot delete the project', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { concurrency, project: { ...project, canDelete: false } },
    });

    expect(screen.getByText('Danger Zone')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Delete' })).not.toBeInTheDocument();
  });

  it('renders an empty Description field when the project has no description', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { concurrency, project: { ...project, description: null } },
    });

    expect(screen.getByLabelText('Description')).toHaveValue('');
  });

  it('defaults the Artifacts Language to English when the project has none set', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { concurrency, project: { ...project, preferredArtifactsLanguage: '' } },
    });

    expect(screen.getByDisplayValue('English')).toBeInTheDocument();
  });

  it('renders the Paused status label for a paused project', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { concurrency, project: { ...project, state: 'paused' } },
    });

    expect(screen.getByText('Paused')).toBeInTheDocument();
  });

  it('renders the Archived status label for an archived project', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { concurrency, project: { ...project, state: 'archived' } },
    });

    expect(screen.getByText('Archived')).toBeInTheDocument();
  });

  it('falls back to the raw state label for an unknown project state', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { concurrency, project: { ...project, state: 'mystery' } },
    });

    expect(screen.getByText('mystery')).toBeInTheDocument();
  });

  it('renders a copy control next to the slug', async () => {
    renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

    const slug = screen.getByText('gateway-service');
    const slugRow = slug.parentElement as HTMLElement;
    const copyBtn = within(slugRow).getByRole('button');

    await userEvent.click(copyBtn);

    expect(screen.getByText('gateway-service')).toBeInTheDocument();
  });

  describe('reserved workers', () => {
    it('submits the limit alongside the rest of the settings', async () => {
      renderAuthedPage(<SettingsPage />, { props: { project, concurrency } });

      const limit = screen.getByLabelText('Reserved workers');
      await userEvent.clear(limit);
      await userEvent.type(limit, '6');

      const save = screen.getByRole('button', { name: 'Save Changes' });
      await waitFor(() => expect(save).toBeEnabled());
      await userEvent.click(save);

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/settings',
        expect.objectContaining({ concurrency: '6' }),
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('sends an empty limit when the field is cleared, which drops the reservation', async () => {
      renderAuthedPage(<SettingsPage />, { props: { project, concurrency: { ...concurrency, maxSessions: 6 } } });

      const limit = screen.getByLabelText('Reserved workers');
      await userEvent.clear(limit);

      const save = screen.getByRole('button', { name: 'Save Changes' });
      await waitFor(() => expect(save).toBeEnabled());
      await userEvent.click(save);

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/settings',
        expect.objectContaining({ concurrency: '' }),
        expect.anything(),
      );
    });

    it('shows the server refusal against the field', () => {
      renderAuthedPage(<SettingsPage />, {
        props: {
          project,
          concurrency,
          errors: { concurrency: "9 exceeds the company's 10 workers." },
        },
      });

      expect(screen.getByText(/exceeds the company's 10 workers/)).toBeInTheDocument();
    });

    it("reports how much of the company's limit is left, and to whom", () => {
      renderAuthedPage(<SettingsPage />, {
        props: {
          project,
          concurrency: {
            ...concurrency,
            companyLimit: 20,
            available: 12,
            allocations: [
              { name: 'Gateway', maxSessions: 3 },
              { name: 'Billing', maxSessions: 5 },
            ],
          },
        },
      });

      expect(screen.getByText(/12 of the company.s 20 is unreserved/)).toBeInTheDocument();
      expect(screen.getByText(/Reserved: Gateway 3, Billing 5/)).toBeInTheDocument();
    });

    it('shows the limit read-only to someone who may not change it', () => {
      renderAuthedPage(<SettingsPage />, {
        props: { project, concurrency: { ...concurrency, canManage: false, maxSessions: 6 } },
      });

      expect(screen.queryByLabelText('Reserved workers')).not.toBeInTheDocument();
      expect(screen.getByText(/only a company admin can change this/)).toBeInTheDocument();
    });
  });

  describe('default task budget', () => {
    const budgetProps = { project, concurrency, features: { taskBudgets: true }, taskBudgetDefaults: [] };

    it('is a panel of its own, outside the general settings form, and hidden with the flag off', () => {
      const { unmount } = renderAuthedPage(<SettingsPage />, { props: budgetProps });

      const panel = screen.getByRole('region', { name: 'Default task budget' });
      expect(panel.closest('form')).toBeNull();
      expect(within(panel).getByRole('textbox', { name: 'Time (minutes)' })).toBeInTheDocument();
      unmount();

      renderAuthedPage(<SettingsPage />, { props: { ...budgetProps, features: { taskBudgets: false } } });
      expect(screen.queryByRole('region', { name: 'Default task budget' })).not.toBeInTheDocument();
    });

    it('saves only the default, with its own Save', async () => {
      renderAuthedPage(<SettingsPage />, { props: budgetProps });

      const panel = screen.getByRole('region', { name: 'Default task budget' });
      await userEvent.type(within(panel).getByRole('textbox', { name: 'Time (minutes)' }), '90');
      await userEvent.click(within(panel).getByRole('button', { name: 'Save' }));

      expect(router.patch).toHaveBeenCalledWith(
        expect.any(String),
        { taskBudgetDefault: { timeBudget: 5400, costBudget: null, tokensBudget: null, runsBudget: null } },
        expect.any(Object),
      );
    });
  });

  describe('ownership transfer', () => {
    const ownership = {
      canTransfer: true,
      candidates: [{ id: 5, name: 'Eve Heir', email: 'eve@example.com', companyAdmin: false, collaborator: true }],
    };

    it('offers Transfer next to the owner to someone who may transfer, and opens the picker', async () => {
      renderAuthedPage(<SettingsPage />, { props: { project, concurrency, ownership } });

      await userEvent.click(screen.getByRole('button', { name: 'Transfer' }));

      const dialog = await screen.findByRole('dialog');
      expect(within(dialog).getByRole('radio', { name: 'Eve Heir' })).toBeInTheDocument();
    });

    it('shows the owner without a Transfer action to everyone else', () => {
      renderAuthedPage(<SettingsPage />, {
        props: { project, concurrency, ownership: { canTransfer: false, candidates: [] } },
      });

      expect(screen.getByText('Dana Owner')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Transfer' })).not.toBeInTheDocument();
    });
  });
});
