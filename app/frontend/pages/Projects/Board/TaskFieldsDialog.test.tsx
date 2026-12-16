import { describe, expect, it, vi } from 'vitest';

import { buildBoardField } from 'test/factories/boardField';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { TaskFieldsDialog } from './TaskFieldsDialog';

const fields = [
  buildBoardField({ id: 1, key: 'start_date', label: 'Start date', fieldType: 'date' }),
  buildBoardField({ id: 2, key: 'stage', label: 'Stage', fieldType: 'enum', options: ['pilot', 'live'], position: 2 }),
];

const renderDialog = (onClose = vi.fn()) =>
  renderPage(<TaskFieldsDialog opened onClose={onClose} projectId={7} fields={fields} />);

const dialog = () => screen.getByRole('dialog', { name: 'Task fields' });

const bodyOf = (spy: ReturnType<typeof answerFetch>, method: string, url: string) =>
  JSON.parse(
    (spy.mock.calls.find(([input, init]) => input === url && init?.method === method)?.[1]?.body as string) ?? 'null',
  );

describe('TaskFieldsDialog', () => {
  it('shows each field with its key and the choices of a choice field', () => {
    renderDialog();

    expect(within(dialog()).getByDisplayValue('Start date')).toBeInTheDocument();
    expect(within(dialog()).getByText('Key: start_date')).toBeInTheDocument();
    expect(within(dialog()).getByText('pilot')).toBeInTheDocument();
    expect(within(dialog()).getByText('live')).toBeInTheDocument();
  });

  it('creates a new field, deletes a removed one and saves the order', async () => {
    const fetchSpy = answerFetch({
      'DELETE /api/v1/projects/7/fields/:id': {},
      'POST /api/v1/projects/7/fields': { id: 3 },
      'PATCH /api/v1/projects/7/fields/reorder': [],
    });
    const onClose = vi.fn();
    renderDialog(onClose);

    await userEvent.click(within(dialog()).getAllByRole('button', { name: 'Remove field' })[1]);
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Add field' }));
    const labels = within(dialog()).getAllByRole('textbox', { name: 'Field label' });
    await userEvent.type(labels[labels.length - 1], 'Hours');
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
    expect(fetchSpy).toHaveBeenCalledWith('/api/v1/projects/7/fields/2', expect.objectContaining({ method: 'DELETE' }));
    expect(bodyOf(fetchSpy, 'POST', '/api/v1/projects/7/fields')).toEqual({
      boardField: { label: 'Hours', fieldType: 'text', options: [], description: null },
    });
    expect(bodyOf(fetchSpy, 'PATCH', '/api/v1/projects/7/fields/reorder')).toEqual({ fieldIds: [1, 3] });
  });

  it('stays open with the reason when the server refuses a field, and a second Save redoes only what failed', async () => {
    let posts = 0;
    const fetchSpy = answerFetch({
      'DELETE /api/v1/projects/7/fields/:id': {},
      'POST /api/v1/projects/7/fields': () =>
        ++posts === 1
          ? jsonResponse({ code: 'validation_failed', message: 'Label is too long' }, 422)
          : { id: 3, key: 'hours' },
      'PATCH /api/v1/projects/7/fields/reorder': [],
    });
    const onClose = vi.fn();
    renderDialog(onClose);

    await userEvent.click(within(dialog()).getAllByRole('button', { name: 'Remove field' })[1]);
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Add field' }));
    const labels = within(dialog()).getAllByRole('textbox', { name: 'Field label' });
    await userEvent.type(labels[labels.length - 1], 'Hours');
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Save' }));

    expect(await screen.findByText('Label is too long')).toBeInTheDocument();
    expect(onClose).not.toHaveBeenCalled();
    expect(within(dialog()).getByDisplayValue('Hours')).toBeInTheDocument();

    await userEvent.click(within(dialog()).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
    const deletes = fetchSpy.mock.calls.filter(([, init]) => init?.method === 'DELETE');
    expect(deletes).toHaveLength(1);
    expect(posts).toBe(2);
  });

  it('asks before discarding an edited field', async () => {
    const onClose = vi.fn();
    renderDialog(onClose);

    await userEvent.type(within(dialog()).getByDisplayValue('Start date'), ' (planned)');
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Cancel' }));

    expect(await screen.findByRole('dialog', { name: 'Discard unsaved changes?' })).toBeInTheDocument();
    expect(onClose).not.toHaveBeenCalled();
  });
});
