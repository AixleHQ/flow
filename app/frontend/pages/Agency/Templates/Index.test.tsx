import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import TemplatesIndex, { type AgencyTemplate } from './Index';

const buildTemplate = (overrides: Partial<AgencyTemplate> = {}): AgencyTemplate => ({
  id: 5,
  name: 'Support desk',
  summary: 'Triage and answer tickets.',
  version: 3,
  updatedAt: '2026-12-01T10:00:00Z',
  installed: [],
  ...overrides,
});

const clients = [
  { id: 1, name: 'Acme' },
  { id: 2, name: 'Globex' },
  { id: 3, name: 'Initech' },
];

const render = (templates: AgencyTemplate[], agency: Parameters<typeof buildAgencyPageProps>[0] = {}) =>
  renderPage(<TemplatesIndex />, { props: { ...buildAgencyPageProps(agency), templates, clients } });

describe('Agency/Templates/Index', () => {
  it('lists the templates with their version and where they are installed', () => {
    render([
      buildTemplate({
        installed: [
          { companyId: 1, version: 3 },
          { companyId: 2, version: 1 },
        ],
      }),
    ]);

    const row = screen.getByRole('row', { name: /Support desk/ });
    expect(within(row).getByText('v3')).toBeInTheDocument();
    expect(within(row).getByText('Triage and answer tickets.')).toBeInTheDocument();
    expect(within(row).getByText('2 of 3 clients')).toBeInTheDocument();
    expect(within(row).getByText('1 on an older version')).toBeInTheDocument();
  });

  it('tells an admin with no templates where publishing happens', () => {
    render([]);

    expect(screen.getByText(/choose Publish as template and pick this agency/)).toBeInTheDocument();
  });

  it('installs a template in the clients chosen, showing what each runs now', async () => {
    render([buildTemplate({ installed: [{ companyId: 2, version: 1 }] })]);

    await userEvent.click(screen.getByRole('button', { name: 'Install Support desk' }));
    const dialog = await screen.findByRole('dialog', { name: 'Install Support desk v3' });
    expect(within(dialog).getByText('v1 installed, updates to v3')).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Install' })).toBeDisabled();

    await userEvent.click(within(dialog).getByRole('checkbox', { name: /Acme/ }));
    await userEvent.click(within(dialog).getByRole('checkbox', { name: /Globex/ }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Install in 1 client and update 1 client' }));

    expect(router.post).toHaveBeenCalledWith(
      '/agency/northwind/templates/install',
      { template_id: 5, company_ids: [1, 2] },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('updates the clients on an older version, and a client already current cannot be chosen', async () => {
    render([
      buildTemplate({
        installed: [
          { companyId: 1, version: 3 },
          { companyId: 2, version: 2 },
        ],
      }),
    ]);

    await userEvent.click(screen.getByRole('button', { name: 'Update Support desk' }));
    const dialog = await screen.findByRole('dialog', { name: 'Install Support desk v3' });
    expect(within(dialog).getByRole('checkbox', { name: /Acme/ })).toBeDisabled();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Update 1 client' }));

    expect(router.post).toHaveBeenCalledWith(
      '/agency/northwind/templates/install',
      { template_id: 5, company_ids: [2] },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('withdraws a template once confirmed', async () => {
    render([buildTemplate()]);

    await userEvent.click(screen.getByRole('button', { name: 'Withdraw Support desk' }));
    const dialog = await screen.findByRole('dialog', { name: 'Withdraw Support desk' });
    expect(router.delete).not.toHaveBeenCalled();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Withdraw' }));

    expect(router.delete).toHaveBeenCalledWith('/agency/northwind/templates/5', { preserveScroll: true });
  });

  it('lets a member see the catalog but not install or withdraw', () => {
    render([buildTemplate()], { role: 'member', canManage: false });

    expect(screen.getByText('Support desk')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install Support desk' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Withdraw Support desk' })).not.toBeInTheDocument();
  });
});
