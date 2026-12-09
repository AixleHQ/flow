import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildAgencyClient, buildClientPerson, buildHandover } from 'test/factories/agencyClients';
import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import AgencyClientShow from './Show';
import type { AgencyClient, ClientPerson, Handover } from './types';

const render = ({
  client = buildAgencyClient(),
  people = [buildClientPerson()],
  handover = buildHandover(),
  canManage = true,
}: { client?: AgencyClient; people?: ClientPerson[]; handover?: Handover; canManage?: boolean } = {}) =>
  renderPage(<AgencyClientShow client={client} people={people} handover={handover} />, {
    props: { ...buildAgencyPageProps({ canManage, role: canManage ? 'admin' : 'member' }), client, people, handover },
  });

describe('Agency client', () => {
  it('names the client, since when it is the agency’s, and opens it for a member', () => {
    render();

    expect(screen.getByRole('heading', { level: 1, name: 'Contoso' })).toBeInTheDocument();
    expect(screen.getByText('Active Customer')).toBeInTheDocument();
    expect(screen.getByText('Your client since Oct 2, 2026 · Proposed by you')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open workspace' })).toHaveAttribute('href', '/company/contoso/projects');
    expect(screen.getByRole('link', { name: 'All clients' })).toHaveAttribute('href', '/agency/northwind/clients');
  });

  it('lists who of the agency works there, in which role, and when they last ran an agent', () => {
    render({
      people: [
        buildClientPerson({ id: 1, name: 'Sam Consultant', role: 'admin' }),
        buildClientPerson({ id: 2, name: 'Kim Intern', email: 'kim@northwind.example', lastActiveAt: null }),
      ],
    });

    const people = within(screen.getByRole('region', { name: 'Your people here' }));
    expect(within(people.getByRole('row', { name: /Sam Consultant/ })).getByText('Admin')).toBeInTheDocument();
    expect(within(people.getByRole('row', { name: /Sam Consultant/ })).getByText('Dec 4, 2026')).toBeInTheDocument();
    expect(within(people.getByRole('row', { name: /Kim Intern/ })).getByText('Employee')).toBeInTheDocument();
    expect(within(people.getByRole('row', { name: /Kim Intern/ })).getByText('Never')).toBeInTheDocument();
  });

  it('says so when nobody of the agency works there', () => {
    render({ people: [], client: buildAgencyClient({ canOpen: false }) });

    const people = within(screen.getByRole('region', { name: 'Your people here' }));
    expect(people.getByText('Nobody from Northwind Partners works here yet.')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Open workspace' })).not.toBeInTheDocument();
  });

  it('shows what stops the day the agency leaves: triggers running as its people, client people without an agent', () => {
    render({
      handover: buildHandover({
        triggers: [
          {
            id: 3,
            name: 'Nightly triage',
            eventType: 'schedule',
            projectId: 9,
            projectName: 'Support',
            runsAs: 'Sam Consultant',
          },
        ],
        peopleWithoutAgent: [
          { id: 20, name: 'Pat Owner' },
          { id: 21, name: 'Lee Ops' },
        ],
      }),
    });

    const handover = within(screen.getByRole('region', { name: 'Hand-over' }));
    expect(handover.getByText('Nightly triage in Support')).toBeInTheDocument();
    expect(handover.getByText('· runs as Sam Consultant')).toBeInTheDocument();
    expect(handover.getByText('Pat Owner, Lee Ops')).toBeInTheDocument();
  });

  it('has nothing to hand over when every trigger runs as the client and everyone has an agent', () => {
    render();

    const handover = within(screen.getByRole('region', { name: 'Hand-over' }));
    expect(handover.getByText(/^None\. Every trigger runs as the client/)).toBeInTheDocument();
    expect(handover.getByText(/^None\. Everyone of theirs/)).toBeInTheDocument();
  });

  it('releases the client once confirmed, saying which triggers stop', async () => {
    render({
      handover: buildHandover({
        triggers: [
          { id: 3, name: 'Nightly triage', eventType: 'schedule', projectId: 9, projectName: 'Support', runsAs: null },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Release client' }));
    const dialog = await screen.findByRole('dialog', { name: 'Release Contoso' });
    expect(within(dialog).getByText('1 trigger runs as one of your people and stops starting.')).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Release client' }));

    expect(router.post).toHaveBeenCalledWith('/agency/northwind/clients/41/release', {}, expect.anything());
  });

  it('lets only an agency admin release a client', () => {
    render({ canManage: false });

    expect(screen.queryByRole('button', { name: 'Release client' })).not.toBeInTheDocument();
  });
});
