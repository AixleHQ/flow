import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it } from 'vitest';

import { renderPage, screen, userEvent, within } from 'test/renderPage';

import type { PageAccessValue } from './pageAccess';
import { PageAccessList } from './PageAccessList';

const pages = [
  { id: 1, name: 'Release notes' },
  { id: 2, name: 'Roadmap' },
  { id: 3, name: 'Research summary' },
];

function Harness({
  initial = { readIds: [], editIds: [] },
  ...props
}: { initial?: PageAccessValue } & Partial<Parameters<typeof PageAccessList>[0]>) {
  const [value, setValue] = useState<PageAccessValue>(initial);
  return (
    <>
      <PageAccessList pages={pages} value={value} onChange={setValue} {...props} />
      <output aria-label="Saved pages">{JSON.stringify(value)}</output>
    </>
  );
}

const saved = () => JSON.parse(screen.getByLabelText('Saved pages').textContent ?? '{}') as PageAccessValue;
const row = (name: string) => screen.getByRole('listitem', { name });

describe('PageAccessList', () => {
  it('adds a page to read, switches it to edit, and removes it', async () => {
    const user = userEvent.setup();
    renderPage(<Harness />);

    await user.click(screen.getByRole('combobox', { name: 'Add a page' }));
    await user.click(await screen.findByRole('option', { name: 'Roadmap' }));

    expect(saved()).toEqual({ readIds: [2], editIds: [] });
    expect(within(row('Roadmap')).getByText('Reads the latest version')).toBeInTheDocument();

    await user.click(within(row('Roadmap')).getByText('Edit'));

    expect(saved()).toEqual({ readIds: [], editIds: [2] });
    expect(within(row('Roadmap')).getByText('Reads it and may publish new versions')).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Remove Roadmap' }));

    expect(saved()).toEqual({ readIds: [], editIds: [] });
    expect(screen.queryByRole('listitem', { name: 'Roadmap' })).not.toBeInTheDocument();
  });

  it('offers only the pages not on the list yet', async () => {
    const user = userEvent.setup();
    renderPage(<Harness initial={{ readIds: [1], editIds: [2] }} />);

    await user.click(screen.getByRole('combobox', { name: 'Add a page' }));

    expect(await screen.findByRole('option', { name: 'Research summary' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Release notes' })).not.toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Roadmap' })).not.toBeInTheDocument();
  });

  it('shows a page on both lists once, as edit, and keeps it on one list after a change', async () => {
    const user = userEvent.setup();
    renderPage(<Harness initial={{ readIds: [3], editIds: [3] }} />);

    expect(screen.getAllByRole('listitem', { name: 'Research summary' })).toHaveLength(1);
    expect(within(row('Research summary')).getByText('Reads it and may publish new versions')).toBeInTheDocument();

    await user.click(within(row('Research summary')).getByText('Read'));

    expect(saved()).toEqual({ readIds: [3], editIds: [] });
  });

  it('shows the pages a step gets from Base Resources and the pages its run makes', () => {
    renderPage(
      <Harness initial={{ readIds: [1], editIds: [] }} inherited={{ readIds: [2], editIds: [3] }} showMadeByRun />,
    );

    expect(within(row('Roadmap')).getByText('From Base Resources')).toBeInTheDocument();
    expect(within(row('Roadmap')).getByText('Read · workflow')).toBeInTheDocument();
    expect(within(row('Research summary')).getByText('Edit · workflow')).toBeInTheDocument();
    expect(within(row('Pages this run makes')).getByText('Edit · automatic')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Remove Roadmap' })).not.toBeInTheDocument();
  });

  it('lists a page given by Base Resources once, with the access the step sets', () => {
    renderPage(<Harness initial={{ readIds: [], editIds: [2] }} inherited={{ readIds: [2], editIds: [] }} />);

    expect(screen.getAllByRole('listitem', { name: 'Roadmap' })).toHaveLength(1);
    expect(within(row('Roadmap')).getByText('Reads it and may publish new versions')).toBeInTheDocument();
  });

  it('cannot be changed when read-only', () => {
    renderPage(<Harness initial={{ readIds: [1], editIds: [] }} readOnly />);

    expect(screen.queryByRole('combobox', { name: 'Add a page' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Remove Release notes' })).not.toBeInTheDocument();
    expect(within(row('Release notes')).getByRole('radio', { name: 'Edit' })).toBeDisabled();
  });
});
