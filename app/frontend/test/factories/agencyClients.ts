import type { AgencyClient, AgencyClientRequest, ClientPerson, Handover } from 'pages/Agency/Clients/types';

// A client the agency proposed, where the viewer works, as Web::Agency::ClientsController lists it.
export const buildAgencyClient = (overrides: Partial<AgencyClient> = {}): AgencyClient => ({
  id: 41,
  name: 'Contoso',
  slug: 'contoso',
  since: '2026-10-02T09:30:00Z',
  source: 'proposed_by_agency',
  accountStatus: 'active_customer',
  peopleCount: 2,
  canOpen: true,
  ...overrides,
});

// A proposal still waiting for the client to create its workspace.
export const buildAgencyClientRequest = (overrides: Partial<AgencyClientRequest> = {}): AgencyClientRequest => ({
  id: 5,
  kind: 'proposal',
  state: 'pending',
  email: 'cto@fabrikam.com',
  workspaceName: 'Fabrikam',
  companyName: null,
  requestedBy: 'Dana Admin',
  createdAt: '2026-12-01T10:00:00Z',
  expiresAt: '2026-12-15T10:00:00Z',
  ...overrides,
});

// One of the agency's people in a client, as Agencies::ClientPeople lists them.
export const buildClientPerson = (overrides: Partial<ClientPerson> = {}): ClientPerson => ({
  id: 12,
  name: 'Sam Consultant',
  email: 'sam@northwind.example',
  role: 'employee',
  lastActiveAt: '2026-12-04T15:00:00Z',
  ...overrides,
});

// Nothing to hand over, as Agencies::Handover#to_h sends it.
export const buildHandover = (overrides: Partial<Handover> = {}): Handover => ({
  triggers: [],
  peopleWithoutAgent: [],
  ...overrides,
});
