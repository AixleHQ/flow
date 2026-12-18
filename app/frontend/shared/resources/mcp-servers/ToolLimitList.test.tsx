import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it } from 'vitest';

import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { ToolLimitList } from './ToolLimitList';
import type { LimitableServer, ToolLimits } from './toolLimits';

const tracker: LimitableServer = { id: 7, name: 'Tracker', transport: 'http' };
const local: LimitableServer = { id: 8, name: 'local', transport: 'stdio' };
const catalogPath = '/api/v1/projects/3/mcp_servers/7/tool_catalog';

const catalog = (overrides = {}) => ({
  tools: [
    { name: 'get_issue', description: 'Read one issue.' },
    { name: 'search_issues', description: null },
    { name: 'update_issue', description: 'Change an issue.' },
  ],
  source: 'catalog',
  fetchedAt: '2026-12-18T00:00:00Z',
  limitable: true,
  transport: 'http',
  oauth: true,
  credentialScope: 'per_user',
  ...overrides,
});

function Harness({ initial = {}, ceiling }: { initial?: ToolLimits; ceiling?: ToolLimits }) {
  const [limits, setLimits] = useState<ToolLimits>(initial);
  return (
    <>
      <ToolLimitList
        projectId={3}
        servers={[tracker, local]}
        limits={limits}
        onChange={setLimits}
        subject="step"
        ceiling={ceiling}
      />
      <output aria-label="Saved limits">{JSON.stringify(limits)}</output>
    </>
  );
}

const saved = () => screen.getByLabelText('Saved limits').textContent;

describe('ToolLimitList', () => {
  it('limits a server to the tools checked in its list', async () => {
    answerFetch({ [`GET ${catalogPath}`]: catalog() });
    renderPage(<Harness />);
    expect(screen.getByText(/Every tool$/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Tool limit for Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tools of Tracker' });
    await userEvent.click(within(dialog).getByText('Only the tools chosen'));
    await userEvent.click(await within(dialog).findByRole('checkbox', { name: 'get_issue' }));
    await userEvent.click(within(dialog).getByRole('checkbox', { name: 'search_issues' }));

    await userEvent.click(within(dialog).getByRole('button', { name: 'Description of get_issue' }));
    expect(within(dialog).getByText('Read one issue.')).toBeVisible();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

    expect(saved()).toBe('{"7":["get_issue","search_issues"]}');
    expect(screen.getByText(/2 tools$/)).toBeInTheDocument();
  });

  it('takes names typed by hand when Flow does not know the tools, and reads the list on request', async () => {
    answerFetch({
      [`GET ${catalogPath}`]: catalog({ tools: [], source: 'none', fetchedAt: null }),
      [`POST ${catalogPath}`]: catalog(),
    });
    renderPage(<Harness initial={{ '7': ['search_issues'] }} />);

    await userEvent.click(screen.getByRole('button', { name: 'Tool limit for Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tools of Tracker' });
    expect(await within(dialog).findByText(/ask an agent that has the server to fill this limit/)).toBeInTheDocument();
    expect(within(dialog).getByText(/with your own connection to Tracker/)).toBeInTheDocument();

    await userEvent.type(within(dialog).getByRole('combobox', { name: 'Tool names' }), 'get_issue{enter}');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Read the tool list' }));

    expect(await within(dialog).findByRole('checkbox', { name: 'get_issue' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'search_issues' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'update_issue' })).not.toBeChecked();
  });

  it('shows what the workflow already allows and marks a tool it refuses', async () => {
    answerFetch({ [`GET ${catalogPath}`]: catalog() });
    renderPage(<Harness initial={{ '7': ['update_issue'] }} ceiling={{ '7': ['get_issue'] }} />);
    expect(screen.getByText(/\(1 refused by the workflow's limit\)/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Tool limit for Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tools of Tracker' });

    expect(within(dialog).getByText(/The workflow already limits Tracker to 1 tool/)).toBeInTheDocument();
    expect(await within(dialog).findByText("Refused by the workflow's limit")).toBeInTheDocument();
  });

  it('says a server that runs in the container cannot be limited', async () => {
    renderPage(<Harness />);
    expect(screen.getByText(/Every tool: no limit on this transport/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Tool limit for local' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tools of local' });

    expect(within(dialog).getByText(/runs inside the agent container/)).toBeInTheDocument();
    expect(within(dialog).queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
  });

  it('gives a server back every tool', async () => {
    answerFetch({ [`GET ${catalogPath}`]: catalog() });
    renderPage(<Harness initial={{ '7': [] }} />);
    expect(screen.getByText(/No tools$/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Tool limit for Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tools of Tracker' });
    expect(within(dialog).getByText(/this step gets none of Tracker's tools/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByText('Every tool'));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

    expect(saved()).toBe('{}');
  });
});
