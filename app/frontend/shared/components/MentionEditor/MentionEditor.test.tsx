import { acceptCompletion, completionStatus, currentCompletions, startCompletion } from '@codemirror/autocomplete';
import { EditorView } from '@codemirror/view';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, waitFor, within } from 'test/renderPage';

import { type MentionCandidate, MentionEditor } from './MentionEditor';

const CANDIDATES: MentionCandidate[] = [
  { kind: 'user', id: 2, name: 'Ana Ruiz' },
  { kind: 'user', id: 3, name: 'Dana Scout' },
  { kind: 'team', id: 5, name: 'Design' },
];

function renderEditor(props: Partial<Parameters<typeof MentionEditor>[0]> = {}) {
  const onChange = vi.fn();
  renderPage(<MentionEditor value="" onChange={onChange} candidates={CANDIDATES} ariaLabel="Comment" {...props} />);
  const textbox = screen.getByRole('textbox', { name: 'Comment' });
  const view = EditorView.findFromDOM(textbox);
  if (!view) throw new Error('no editor view');
  return { textbox, view, onChange };
}

function typeAt(view: EditorView, text: string) {
  const at = view.state.doc.length;
  view.dispatch({
    changes: { from: at, insert: text },
    selection: { anchor: at + text.length },
    userEvent: 'input.type',
  });
}

async function openList(view: EditorView) {
  startCompletion(view);
  await waitFor(() => expect(completionStatus(view.state)).toBe('active'));
}

describe('MentionEditor', () => {
  it('draws mention tokens as @Name pills', () => {
    const { textbox } = renderEditor({ value: 'Ask @[Ana Ruiz](user:2) and @[Design](team:5) now' });

    expect(textbox).toHaveTextContent('Ask @Ana Ruiz and @Design now');
    expect(textbox).not.toHaveTextContent('(user:2)');
  });

  it('offers people and teams whose names start with what follows @, and writes the picked one as a token', async () => {
    const { view, onChange } = renderEditor();

    typeAt(view, 'Which one, @d');
    await openList(view);
    expect(currentCompletions(view.state).map((c) => c.label)).toEqual(['Dana Scout', 'Design']);
    const list = screen.getByRole('listbox');
    expect(within(list).getAllByRole('option')[1]).toHaveTextContent('Designteam');

    // The editor ignores Enter for a moment after the list opens, so fast typing does not pick a row.
    await waitFor(() => expect(acceptCompletion(view)).toBe(true));
    expect(onChange).toHaveBeenLastCalledWith('Which one, @[Dana Scout](user:3) ');
  });

  it('matches any word of a name and marks the part that matched', async () => {
    const { view } = renderEditor();

    typeAt(view, '@ru');
    await openList(view);

    const option = within(screen.getByRole('listbox')).getByRole('option');
    expect(option).toHaveTextContent('Ana Ruiz');
    expect(within(option).getByText('Ru')).toHaveClass('cm-completionMatchedText');
  });

  it('does not open the list for an @ inside a word', async () => {
    const { view } = renderEditor();

    typeAt(view, 'mail ana@ru');
    startCompletion(view);

    await waitFor(() => expect(completionStatus(view.state)).toBeNull());
  });

  it('removes a whole mention with one Backspace', () => {
    const { view, onChange } = renderEditor({ value: 'Ask @[Ana Ruiz](user:2)' });

    view.dispatch({ selection: { anchor: view.state.doc.length } });
    view.contentDOM.dispatchEvent(new KeyboardEvent('keydown', { key: 'Backspace', bubbles: true }));

    expect(onChange).toHaveBeenLastCalledWith('Ask ');
  });

  it('sends on Mod+Enter (Ctrl off a Mac) and cancels on Escape', () => {
    const onSubmit = vi.fn();
    const onCancel = vi.fn();
    const { view } = renderEditor({ value: 'Done', onSubmit, onCancel });

    view.contentDOM.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true }));
    view.contentDOM.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));

    expect(onSubmit).toHaveBeenCalledTimes(1);
    expect(onCancel).toHaveBeenCalledTimes(1);
  });

  it('keeps Escape from Mantine while the list is open', async () => {
    const { view, textbox } = renderEditor();
    expect(textbox).not.toHaveAttribute('data-mantine-stop-propagation');

    typeAt(view, '@a');
    await openList(view);

    expect(textbox).toHaveAttribute('data-mantine-stop-propagation', 'true');
  });

  it('keeps Escape from Mantine when the field cancels on it', () => {
    const { textbox } = renderEditor({ onCancel: vi.fn() });

    expect(textbox).toHaveAttribute('data-mantine-stop-propagation', 'true');
  });
});
