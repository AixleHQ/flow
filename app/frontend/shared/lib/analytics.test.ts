import { describe, expect, it } from 'vitest';

import { featureArea, maskText, recordablePage, sanitizeEvent } from './analytics';

type Event = Parameters<typeof sanitizeEvent>[0];

describe('sanitizeEvent', () => {
  it('takes tokens and personal query parameters out of every URL property, and drops the page title', () => {
    const event = {
      event: '$pageview',
      properties: {
        $current_url: 'https://flow.example.com/invitations/s3cr3t?email=dana%40acme.test',
        $pathname: '/login/magic/abc',
        $referrer: 'https://flow.example.com/workspace/confirm?token=t0k',
        title: 'Billing — Acme',
      },
      $set_once: { $initial_current_url: 'https://flow.example.com/password/reset/r3set' },
    } as unknown as Event;

    const clean = sanitizeEvent(event) as unknown as {
      properties: Record<string, unknown>;
      $set_once: Record<string, unknown>;
    };

    expect(clean.properties.$current_url).toBe('https://flow.example.com/invitations/:token');
    expect(clean.properties.$pathname).toBe('/login/magic/:token');
    expect(clean.properties.$referrer).toBe('https://flow.example.com/workspace/confirm');
    expect(clean.properties).not.toHaveProperty('title');
    expect(clean.$set_once.$initial_current_url).toBe('https://flow.example.com/password/reset/:token');
  });

  it("scrubs the page addresses a heatmap's points are keyed by, and drops the points of a token page", () => {
    const point = (x: number) => ({ x, y: 10, target_fixed: false, type: 'click' });
    const event = {
      event: '$$heatmap',
      properties: {
        $current_url: 'https://flow.example.com/projects',
        $heatmap_data: {
          'https://flow.example.com/projects?code=c0de#board': [point(1)],
          'https://flow.example.com/projects': [point(2)],
          'https://flow.example.com/invitations/s3cr3t': [point(3)],
        },
      },
    } as unknown as Event;

    const clean = sanitizeEvent(event) as unknown as { properties: Record<string, unknown> };

    expect(clean.properties.$heatmap_data).toEqual({ 'https://flow.example.com/projects': [point(1), point(2)] });
  });

  it('drops a heatmap event whose points were all on token pages', () => {
    const event = {
      event: '$$heatmap',
      properties: {
        $current_url: 'https://flow.example.com/projects',
        $heatmap_data: { 'https://flow.example.com/login/magic/abc': [{ x: 1, y: 1, type: 'click' }] },
      },
    } as unknown as Event;

    expect(sanitizeEvent(event)).toBeNull();
  });
});

describe('maskText', () => {
  it('masks everything outside static navigation', () => {
    const nav = document.createElement('nav');
    nav.setAttribute('data-ph-unmask', '');
    const link = document.createElement('a');
    nav.appendChild(link);
    const cell = document.createElement('td');

    expect(maskText('Board', link)).toBe('Board');
    expect(maskText('Acme Robotics', cell)).toBe('**** ********');
  });
});

describe('featureArea', () => {
  it.each([
    ['Projects/Board/BoardPage', 'board'],
    ['Projects/WorkflowRuns', 'workflows'],
    ['Company/Settings/BillingPage', 'billing'],
    ['Company/Settings/GeneralPage', 'settings'],
    ['Projects/McpServers', 'resources'],
    ['Workspaces/NewPage', 'onboarding'],
    ['Docs/DocsPage', 'docs'],
    ['Projects/IndexPage', 'projects'],
    ['Projects/Overview/OverviewPage', 'projects'],
  ])('puts %s under %s', (component, area) => {
    expect(featureArea(component)).toBe(area);
  });
});

describe('recordablePage', () => {
  it.each(['Auth/LoginPage', 'Workspaces/NewPage', 'Invitations/Show', 'Agency/Invitation', 'Legal/AcceptPage'])(
    'never records %s, shown before the Terms of Use are accepted',
    (component) => {
      expect(recordablePage(component)).toBe(false);
    },
  );

  it('records the app itself', () => {
    expect(recordablePage('Projects/Board/BoardPage')).toBe(true);
    expect(recordablePage('Company/Settings/BillingPage')).toBe(true);
  });
});
