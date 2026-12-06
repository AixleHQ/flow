import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { buildCoderRunner, buildRunner } from 'test/factories/runner';
import { renderAuthedPage, screen, within } from 'test/renderPage';

import { countsHeading, RunnersTable } from './RunnersTable';

const pathFor = (runner: { id: number }) => `/company/settings/runners/${runner.id}`;

describe('RunnersTable', () => {
  it('counts machines on a list of manual runners, environments on coder runners, and says both on a mixed list', () => {
    const manual = buildRunner({ machines: { busy: 1, total: 3 } });
    const coder = buildCoderRunner({ machines: { busy: 2, total: 4 } });

    expect(countsHeading([manual])).toBe('Machines busy/total');
    expect(countsHeading([coder])).toBe('Environments busy/total');
    expect(countsHeading([manual, coder])).toBe('Machines / environments busy/total');
  });

  it('lists a coder runner with its type, status and environments busy/total', () => {
    renderAuthedPage(
      <RunnersTable runners={[buildCoderRunner({ machines: { busy: 2, total: 4 } })]} pathFor={pathFor} />,
    );

    expect(screen.getByRole('columnheader', { name: 'Environments busy/total' })).toBeInTheDocument();
    const row = screen.getByRole('row', { name: /cloud-farm/ });
    expect(within(row).getByText('Coder')).toBeInTheDocument();
    expect(within(row).getByText('Connected')).toBeInTheDocument();
    expect(within(row).getByText('2/4')).toBeInTheDocument();
    expect(within(row).queryByText(/idle/)).not.toBeInTheDocument();
  });

  it('shows how many idle environments a coder runner has beside its name', () => {
    renderAuthedPage(
      <RunnersTable runners={[buildCoderRunner({ machines: { busy: 1, total: 4, idle: 2 } })]} pathFor={pathFor} />,
    );

    const row = screen.getByRole('row', { name: /cloud-farm/ });
    expect(within(row).getByText('2 idle')).toBeInTheDocument();
  });
});
