import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { makeFormStub, renderAuthedPage, renderPage, screen, userEvent, within } from 'test/renderPage';

import { CreateProjectModal } from './CreateProjectModal';

describe('shared/components/CreateProjectModal', () => {
  it('renders the form fields and actions when opened', () => {
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />);

    const dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('Create New Project')).toBeInTheDocument();
    expect(within(dialog).getByRole('textbox', { name: 'Project Name' })).toBeInTheDocument();
    expect(within(dialog).getByRole('textbox', { name: 'Description' })).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Create' })).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Cancel' })).toBeInTheDocument();
  });

  it('offers who sees the project, company admins by default', () => {
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />);

    const picker = screen.getByRole('radiogroup', { name: 'Who sees this project' });
    expect(within(picker).getByRole('radio', { name: 'Company admins' })).toBeChecked();
    expect(within(picker).getByRole('radio', { name: 'Company owners' })).not.toBeChecked();
    expect(within(picker).getByRole('radio', { name: 'Only me' })).not.toBeChecked();
  });

  it('creates a private project when Only me is picked', async () => {
    const form = makeFormStub({ name: 'Sandbox', description: '', visibility: 'company_admins' });
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    await userEvent.click(screen.getByRole('radio', { name: 'Only me' }));

    expect(form.setData).toHaveBeenCalledWith('visibility', 'private');
  });

  it('does not render the modal content when closed', () => {
    renderPage(<CreateProjectModal opened={false} onClose={vi.fn()} />);

    expect(screen.queryByText('Create New Project')).not.toBeInTheDocument();
  });

  it('disables the Create button when the name is empty', () => {
    const form = makeFormStub({ name: '', description: '' });
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    expect(screen.getByRole('button', { name: 'Create' })).toBeDisabled();
  });

  it('disables the Create button when the name is only whitespace', () => {
    const form = makeFormStub({ name: '   ', description: '' });
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    expect(screen.getByRole('button', { name: 'Create' })).toBeDisabled();
  });

  it('creates the project in the company shown', async () => {
    const form = makeFormStub({ name: 'Onboarding Revamp', description: 'A fresh start' });
    renderAuthedPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    const createButton = screen.getByRole('button', { name: 'Create' });
    expect(createButton).toBeEnabled();
    await userEvent.click(createButton);

    expect(form.transform).toHaveBeenCalled();
    expect(form.post).toHaveBeenCalledWith(
      '/company/test-company/projects',
      expect.objectContaining({ onSuccess: expect.any(Function) }),
    );
  });

  it('asks before discarding a typed project on Cancel, then resets, clears errors and closes', async () => {
    const onClose = vi.fn();
    const form = makeFormStub({ name: 'Draft', description: '' });
    renderPage(<CreateProjectModal opened onClose={onClose} />, { form });

    await userEvent.click(screen.getByRole('button', { name: 'Cancel' }));

    const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
    expect(screen.getByRole('dialog', { name: 'Create New Project' })).toBeInTheDocument();
    expect(form.reset).not.toHaveBeenCalled();
    expect(onClose).not.toHaveBeenCalled();

    await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

    expect(form.reset).toHaveBeenCalled();
    expect(form.clearErrors).toHaveBeenCalled();
    expect(onClose).toHaveBeenCalledTimes(1);
    expect(form.post).not.toHaveBeenCalled();
  });

  it('asks before the X discards a typed description', async () => {
    const onClose = vi.fn();
    const form = makeFormStub({ name: '', description: 'Customer onboarding' });
    renderPage(<CreateProjectModal opened onClose={onClose} />, { form });

    await userEvent.click(
      within(screen.getByRole('dialog', { name: 'Create New Project' })).getByRole('button', { name: 'Clear' }),
    );

    expect(await screen.findByRole('dialog', { name: 'Discard unsaved changes?' })).toBeInTheDocument();
    expect(onClose).not.toHaveBeenCalled();
  });

  it('closes an empty form straight away, without asking', async () => {
    const onClose = vi.fn();
    renderPage(<CreateProjectModal opened onClose={onClose} />);

    await userEvent.click(
      within(screen.getByRole('dialog', { name: 'Create New Project' })).getByRole('button', { name: 'Clear' }),
    );

    expect(onClose).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
  });

  it('shows a validation error alert when the name field has an error', () => {
    const form = makeFormStub({ name: '', description: '' });
    form.errors = { name: ['has already been taken'] } as unknown as Record<string, string>;
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    // The message renders both in the Alert (role=alert) and on the TextInput's error,
    // so scope the assertion to the alert to avoid a multiple-match throw.
    expect(within(screen.getByRole('alert')).getByText('Name has already been taken')).toBeInTheDocument();
  });

  it('shows errors on attributes the form has no field for, labelled by attribute', () => {
    const form = makeFormStub({ name: 'Roadmap', description: '' });
    form.errors = {
      slug: ["can't be blank", 'only allows lowercase letters, numbers, and hyphens'],
      base: ['Board could not be created'],
    } as unknown as Record<string, string>;
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    const alert = screen.getByRole('alert');
    expect(within(alert).getByText("Slug can't be blank")).toBeInTheDocument();
    expect(within(alert).getByText('Slug only allows lowercase letters, numbers, and hyphens')).toBeInTheDocument();
    expect(within(alert).getByText('Board could not be created')).toBeInTheDocument();
  });

  it('labels a multi-word attribute in plain words', () => {
    const form = makeFormStub({ name: 'Docs', description: '' });
    form.errors = { preferred_artifacts_language: 'is not included in the list' } as Record<string, string>;
    renderPage(<CreateProjectModal opened onClose={vi.fn()} />, { form });

    expect(
      within(screen.getByRole('alert')).getByText('Preferred artifacts language is not included in the list'),
    ).toBeInTheDocument();
  });
});
