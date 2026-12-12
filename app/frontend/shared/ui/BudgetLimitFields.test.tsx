import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent } from 'test/renderPage';

import { BudgetLimitFields } from './BudgetLimitFields';

const values = { time: '', cost: '', tokens: '', runs: '5' };
const unlimited = { time: false, cost: false, tokens: false, runs: false };

describe('BudgetLimitFields', () => {
  it('shows the four measures with a checkbox for no limit by default', () => {
    renderPage(
      <BudgetLimitFields values={values} onChange={vi.fn()} unlimited={unlimited} onUnlimitedChange={vi.fn()} />,
    );

    expect(screen.getAllByRole('textbox')).toHaveLength(4);
    expect(screen.getAllByRole('checkbox')).toHaveLength(4);
  });

  it('shows only the given measures', () => {
    renderPage(<BudgetLimitFields values={values} measures={['runs']} onChange={vi.fn()} />);

    expect(screen.getAllByRole('textbox')).toHaveLength(1);
    expect(screen.getByLabelText('Runs')).toHaveValue('5');
  });

  it('offers no limit as a button that reports the toggled value', async () => {
    const onUnlimitedChange = vi.fn();
    renderPage(
      <BudgetLimitFields
        values={values}
        measures={['runs']}
        unlimited={unlimited}
        unlimitedControl="button"
        onChange={vi.fn()}
        onUnlimitedChange={onUnlimitedChange}
      />,
    );

    expect(screen.queryByRole('checkbox')).toBeNull();
    await userEvent.click(screen.getByRole('button', { name: /No limit for this task/ }));

    expect(onUnlimitedChange).toHaveBeenCalledWith('runs', true);
  });
});
