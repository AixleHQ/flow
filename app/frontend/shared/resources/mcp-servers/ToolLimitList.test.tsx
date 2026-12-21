import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it } from 'vitest';

import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { ToolLimitList } from './ToolLimitList';
import type { LimitableServer, ToolLimits } from './toolLimits';

const tracker: LimitableServer = { id: 7, name: 'Tracker', transport: 'http' };
const local: LimitableServer = { id: 8, name: 'local', transport: 'stdio' };
const legacy: LimitableServer = { id: 9, name: 'legacy', transport: 'sse' };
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

function Harness({
  initial = {},
  ceiling,
  servers = [tracker, local],
  readOnly,
}: {
  initial?: ToolLimits;
  ceiling?: ToolLimits;
  servers?: LimitableServer[];
  readOnly?: boolean;
}) {
  const [limits, setLimits] = useState<ToolLimits>(initial);
  return (
    <>
      <ToolLimitList
        projectId={3}
        servers={servers}
        limits={limits}
        onChange={setLimits}
        subject="step"
        ceiling={ceiling}
        readOnly={readOnly}
      />
      <output aria-label="Saved limits">{JSON.stringify(limits)}</output>
    </>
  );
}

const saved = () => screen.getByLabelText('Saved limits').textContent;

describe('ToolLimitList', () => {
  const row = (name: string) => screen.getByRole('listitem', { name });

  it('limits a server to the tools checked in its list', async () => {
    answerFetch({ [`GET ${catalogPath}`]: catalog() });
    renderPage(<Harness />);
    expect(within(row('Tracker')).getByText('All tools')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Limit the tools of Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tracker tools for this step' });
    await userEvent.click(within(dialog).getByRole('radio', { name: 'Only the tools I pick' }));
    await userEvent.click(await within(dialog).findByRole('checkbox', { name: 'get_issue' }));
    await userEvent.click(within(dialog).getByRole('checkbox', { name: 'search_issues' }));
    expect(within(dialog).getByText('Read one issue.')).toBeVisible();
    expect(within(dialog).getByText('2 of 3 picked')).toBeInTheDocument();

    await userEvent.click(within(dialog).getByText('Picked 2'));
    expect(within(dialog).queryByRole('checkbox', { name: 'update_issue' })).not.toBeInTheDocument();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Save limit' }));

    expect(saved()).toBe('{"7":["get_issue","search_issues"]}');
    expect(within(row('Tracker')).getByText('2 tools')).toBeInTheDocument();
    expect(within(row('Tracker')).getByText('search_issues')).toBeInTheDocument();
  });

  it('takes names typed by hand when Flow does not know the tools, and reads the list on request', async () => {
    answerFetch({
      [`GET ${catalogPath}`]: catalog({ tools: [], source: 'none', fetchedAt: null }),
      [`POST ${catalogPath}`]: catalog(),
    });
    renderPage(<Harness initial={{ '7': ['search_issues'] }} />);

    await userEvent.click(screen.getByRole('button', { name: 'Edit the tool limit of Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tracker tools for this step' });
    expect(await within(dialog).findByText("Flow doesn't know Tracker's tools yet")).toBeInTheDocument();
    expect(within(dialog).getByText(/with your own connection to Tracker/)).toBeInTheDocument();
    expect(within(dialog).getByText(/fill this limit through your personal MCP/)).toBeInTheDocument();

    await userEvent.type(within(dialog).getByRole('combobox', { name: 'Tool names' }), 'get_issue{enter}');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Read the tool list' }));

    expect(await within(dialog).findByRole('checkbox', { name: 'get_issue' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'search_issues' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'update_issue' })).not.toBeChecked();
  });

  it('shows what the workflow already allows and marks a tool it refuses', async () => {
    answerFetch({ [`GET ${catalogPath}`]: catalog() });
    renderPage(<Harness initial={{ '7': ['update_issue'] }} ceiling={{ '7': ['get_issue'] }} />);
    expect(within(row('Tracker')).getByText("1 tool is outside the workflow's limit")).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Edit the tool limit of Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tracker tools for this step' });

    expect(within(dialog).getByText(/The workflow allows 1 tool of Tracker/)).toBeInTheDocument();
    expect(await within(dialog).findByText("Outside the workflow's limit · stays refused")).toBeInTheDocument();
  });

  it("shows the workflow's limit on a server the step leaves alone", () => {
    renderPage(<Harness ceiling={{ '7': ['get_issue'] }} />);

    expect(within(row('Tracker')).getByText('1 tool · workflow')).toBeInTheDocument();
    expect(within(row('Tracker')).getByText('get_issue')).toBeInTheDocument();
  });

  it('says on its row why a server that runs in the container cannot be limited', async () => {
    renderPage(<Harness />);
    expect(within(row('local')).getByText("All tools · can't limit")).toBeInTheDocument();
    expect(within(row('local')).queryByRole('button', { name: /Limit/ })).not.toBeInTheDocument();

    await userEvent.hover(screen.getByRole('button', { name: "Why local can't be limited" }));

    expect(await screen.findByText(/runs inside the agent's container/)).toBeInTheDocument();
  });

  it('gives a server back every tool', async () => {
    answerFetch({ [`GET ${catalogPath}`]: catalog() });
    renderPage(<Harness initial={{ '7': [] }} />);
    expect(within(row('Tracker')).getByText('No tools')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Edit the tool limit of Tracker' }));
    const dialog = await screen.findByRole('dialog', { name: 'Tracker tools for this step' });
    expect(await within(dialog).findByText(/this step gets none of Tracker's tools/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('radio', { name: 'All tools' }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save limit' }));

    expect(saved()).toBe('{}');
  });

  it("says agents don't get a limited server that left http, and removes its limit", async () => {
    renderPage(<Harness servers={[tracker, legacy]} initial={{ '7': ['get_issue'], '9': ['get_issue'] }} />);

    expect(
      within(row('legacy')).getByText(
        "Agents don't get this server: it has a tool limit, and a server on the legacy SSE transport can't take one",
      ),
    ).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Remove the tool limit of legacy' }));

    expect(saved()).toBe('{"7":["get_issue"]}');
    expect(within(row('legacy')).getByText("All tools · can't limit")).toBeInTheDocument();
  });

  it("sends a step to the workflow when the workflow's limit keeps a server from agents", async () => {
    renderPage(<Harness servers={[legacy]} ceiling={{ '9': [] }} />);

    expect(within(row('legacy')).getByText(/the workflow's limit covers it/)).toBeInTheDocument();
    expect(within(row('legacy')).queryByRole('button', { name: /Remove/ })).not.toBeInTheDocument();
    await userEvent.hover(screen.getByRole('button', { name: "Why agents don't get legacy" }));

    expect(await screen.findByText(/Remove the limit from the workflow's base resources/)).toBeInTheDocument();
  });

  it('offers no removal on a read-only list', () => {
    renderPage(<Harness servers={[legacy]} initial={{ '9': ['get_issue'] }} readOnly />);

    expect(within(row('legacy')).getByText(/Agents don't get this server/)).toBeInTheDocument();
    expect(within(row('legacy')).queryByRole('button', { name: /Remove/ })).not.toBeInTheDocument();
  });
});
