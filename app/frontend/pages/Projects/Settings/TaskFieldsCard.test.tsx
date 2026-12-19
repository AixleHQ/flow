import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildBoardField } from 'test/factories/boardField';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { visitHeld } from 'test/inertiaVisit';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { TaskFieldsCard } from './TaskFieldsCard';

const fields = [
  buildBoardField({ id: 1, key: 'start_date', label: 'Start date', fieldType: 'date' }),
  buildBoardField({ id: 2, key: 'stage', label: 'Stage', fieldType: 'enum', options: ['pilot', 'live'], position: 2 }),
];

const renderCard = ({ canEdit = true, shown = fields } = {}) =>
  renderPage(<TaskFieldsCard projectId={7} fields={shown} canEdit={canEdit} />);

const card = () => screen.getByRole('region', { name: 'Task fields' });

const bodyOf = (spy: ReturnType<typeof answerFetch>, method: string, url: string) =>
  JSON.parse(
    (spy.mock.calls.find(([input, init]) => input === url && init?.method === method)?.[1]?.body as string) ?? 'null',
  );

describe('TaskFieldsCard', () => {
  it('shows each field with its key and the choices of a choice field', () => {
    renderCard();

    expect(within(card()).getByDisplayValue('Start date')).toBeInTheDocument();
    expect(within(card()).getByText('Key: start_date')).toBeInTheDocument();
    expect(within(card()).getByText('pilot')).toBeInTheDocument();
    expect(within(card()).getByText('live')).toBeInTheDocument();
    expect(within(card()).queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
  });

  it('shows a viewer the fields without a way to change them', () => {
    renderCard({ canEdit: false });

    expect(within(card()).getByText('Start date')).toBeInTheDocument();
    expect(within(card()).getByText('Key: stage')).toBeInTheDocument();
    expect(within(card()).getByText('Choice')).toBeInTheDocument();
    expect(within(card()).getByText('pilot')).toBeInTheDocument();
    expect(within(card()).queryByRole('textbox')).not.toBeInTheDocument();
    expect(within(card()).queryByRole('button')).not.toBeInTheDocument();
  });

  it('says the project has no fields yet, and offers Add field to a writer only', async () => {
    renderCard({ shown: [] });

    expect(within(card()).getByText('This project has no task fields yet.')).toBeInTheDocument();
    await userEvent.click(within(card()).getByRole('button', { name: 'Add field' }));
    expect(within(card()).getByRole('textbox', { name: 'Field label' })).toBeInTheDocument();
  });

  it('gives a viewer of a project without fields nothing to add', () => {
    renderCard({ canEdit: false, shown: [] });

    expect(within(card()).getByText('This project has no task fields yet.')).toBeInTheDocument();
    expect(within(card()).queryByRole('button', { name: 'Add field' })).not.toBeInTheDocument();
  });

  it('creates a new field, deletes a removed one, saves the order and reloads the fields', async () => {
    const fetchSpy = answerFetch({
      'DELETE /api/v1/projects/7/fields/:id': {},
      'POST /api/v1/projects/7/fields': { id: 3, key: 'hours' },
      'PATCH /api/v1/projects/7/fields/reorder': [],
    });
    renderCard();

    await userEvent.click(within(card()).getAllByRole('button', { name: 'Remove field' })[1]);
    await userEvent.click(within(card()).getByRole('button', { name: 'Add field' }));
    const labels = within(card()).getAllByRole('textbox', { name: 'Field label' });
    await userEvent.type(labels[labels.length - 1], 'Hours');
    await userEvent.click(within(card()).getByRole('button', { name: 'Save' }));

    expect(await screen.findByText('Task fields saved')).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledWith('/api/v1/projects/7/fields/2', expect.objectContaining({ method: 'DELETE' }));
    expect(bodyOf(fetchSpy, 'POST', '/api/v1/projects/7/fields')).toEqual({
      boardField: { label: 'Hours', fieldType: 'text', options: [], description: null },
    });
    expect(bodyOf(fetchSpy, 'PATCH', '/api/v1/projects/7/fields/reorder')).toEqual({ fieldIds: [1, 3] });
    expect(router.reload).toHaveBeenCalledWith({ only: ['board_fields'] });
    expect(within(card()).getByText('Key: hours')).toBeInTheDocument();
    expect(within(card()).queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
  });

  it('keeps the input with the reason when the server refuses a field, and a second Save redoes only what failed', async () => {
    let posts = 0;
    const fetchSpy = answerFetch({
      'DELETE /api/v1/projects/7/fields/:id': {},
      'POST /api/v1/projects/7/fields': () =>
        ++posts === 1
          ? jsonResponse({ code: 'validation_failed', message: 'Label is too long' }, 422)
          : { id: 3, key: 'hours' },
      'PATCH /api/v1/projects/7/fields/reorder': [],
    });
    renderCard();

    await userEvent.click(within(card()).getAllByRole('button', { name: 'Remove field' })[1]);
    await userEvent.click(within(card()).getByRole('button', { name: 'Add field' }));
    const labels = within(card()).getAllByRole('textbox', { name: 'Field label' });
    await userEvent.type(labels[labels.length - 1], 'Hours');
    await userEvent.click(within(card()).getByRole('button', { name: 'Save' }));

    expect(await screen.findByText('Label is too long')).toBeInTheDocument();
    expect(within(card()).getByDisplayValue('Hours')).toBeInTheDocument();
    expect(router.reload).not.toHaveBeenCalled();

    await userEvent.click(within(card()).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalledWith({ only: ['board_fields'] }));
    const deletes = fetchSpy.mock.calls.filter(([, init]) => init?.method === 'DELETE');
    expect(deletes).toHaveLength(1);
    expect(posts).toBe(2);
  });

  it('asks before leaving with an edited field, and Cancel puts the saved fields back', async () => {
    renderCard();
    expect(visitHeld('/company/projects')).toBe(false);

    await userEvent.type(within(card()).getByDisplayValue('Start date'), ' (planned)');
    expect(visitHeld('/company/projects')).toBe(true);
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Keep editing' }));

    await userEvent.click(within(card()).getByRole('button', { name: 'Cancel' }));

    expect(within(card()).getByDisplayValue('Start date')).toBeInTheDocument();
    expect(visitHeld('/company/projects')).toBe(false);
  });

  it('keeps an edit in progress when the page reloads the same fields, and shows fields that changed', async () => {
    const { rerender } = renderCard();
    await userEvent.type(within(card()).getByDisplayValue('Start date'), ' (planned)');

    rerender(<TaskFieldsCard projectId={7} fields={fields.map((field) => ({ ...field }))} canEdit />);
    expect(within(card()).getByDisplayValue('Start date (planned)')).toBeInTheDocument();

    rerender(<TaskFieldsCard projectId={7} fields={[{ ...fields[0], label: 'Kick-off' }]} canEdit />);
    expect(within(card()).getByDisplayValue('Kick-off')).toBeInTheDocument();
    expect(within(card()).queryByDisplayValue('Stage')).not.toBeInTheDocument();
  });
});
