import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { buildRunnerSummary } from 'test/factories/runner';
import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import { StepRunnerField } from './StepRunnerField';

const ON = { features: { externalRunners: true } };
const runners = [buildRunnerSummary({ id: 4, name: 'Prod VPC' }), buildRunnerSummary({ id: 5, name: 'GPU box' })];

describe('StepRunnerField', () => {
  it('renders nothing without external runners', () => {
    renderAuthedPage(<StepRunnerField runners={runners} runnerId={null} readOnly={false} onChange={vi.fn()} />);

    expect(screen.queryByRole('combobox', { name: 'Runner' })).not.toBeInTheDocument();
  });

  it("defaults to the run's runner and picks another runner for the step", async () => {
    const onChange = vi.fn();
    renderAuthedPage(<StepRunnerField runners={runners} runnerId={null} readOnly={false} onChange={onChange} />, {
      props: ON,
    });

    expect(screen.getByRole('combobox', { name: 'Runner' })).toHaveValue("The run's runner (default)");
    await userEvent.click(screen.getByRole('combobox', { name: 'Runner' }));
    await userEvent.click(await screen.findByRole('option', { name: 'GPU box · Connected' }));

    expect(onChange).toHaveBeenCalledWith(5);
  });

  it('warns about a runner that was disabled, and keeps it selected', () => {
    const disabled = [buildRunnerSummary({ id: 4, name: 'Prod VPC', status: 'disabled' })];
    renderAuthedPage(<StepRunnerField runners={disabled} runnerId={4} readOnly={false} onChange={vi.fn()} />, {
      props: ON,
    });

    expect(screen.getByText(/Runner "Prod VPC" is disabled\./)).toBeInTheDocument();
  });

  it('warns about a runner the project cannot see', () => {
    renderAuthedPage(<StepRunnerField runners={runners} runnerId={77} readOnly={false} onChange={vi.fn()} />, {
      props: ON,
    });

    expect(screen.getByText(/not available to this project/)).toBeInTheDocument();
  });

  it("discloses who operates the step's runner and whose agent login it receives", () => {
    const operated = [buildRunnerSummary({ id: 4, name: 'Prod VPC', operatedBy: 'Acme IT' })];
    renderAuthedPage(<StepRunnerField runners={operated} runnerId={4} readOnly={false} onChange={vi.fn()} />, {
      props: ON,
    });

    expect(
      screen.getByText(
        /The agent login of whoever launches this workflow is used on this runner, which is operated by/,
      ),
    ).toBeInTheDocument();
    expect(screen.getByText('Acme IT')).toBeInTheDocument();
  });

  it('shows no disclosure for the default runner', () => {
    renderAuthedPage(<StepRunnerField runners={runners} runnerId={null} readOnly={false} onChange={vi.fn()} />, {
      props: ON,
    });

    expect(screen.queryByText(/agent login/)).not.toBeInTheDocument();
  });
});
