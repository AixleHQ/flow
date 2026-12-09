// What Web::Agency::ClientsController renders (keys camelized on the way out).

import type { AccountStatus } from 'shared/components/TenantDashboard/types';

export type AttachmentSource = 'proposed_by_agency' | 'requested_by_agency' | 'operator';

export interface AgencyClient {
  id: number;
  name: string;
  slug: string;
  /** When the workspace became the agency's, as an ISO 8601 UTC instant. */
  since: string;
  source: AttachmentSource;
  accountStatus: AccountStatus;
  /** The agency's people working there; the client page does not count them. */
  peopleCount: number;
  /** Whether the viewer is a member there, so the workspace opens for them. */
  canOpen: boolean;
}

export interface AgencyClientRequest {
  id: number;
  /** A proposal names a workspace that does not exist yet; a request asks an existing one. */
  kind: 'proposal' | 'request';
  state: 'pending' | 'awaiting_approval';
  email: string;
  workspaceName: string | null;
  companyName: string | null;
  requestedBy: string | null;
  createdAt: string;
  expiresAt: string;
}

export interface ClientPerson {
  id: number;
  name: string;
  email: string;
  role: 'admin' | 'employee' | 'viewer';
  lastActiveAt: string | null;
}

export interface HandoverTrigger {
  id: number;
  name: string | null;
  eventType: string;
  projectId: number;
  projectName: string;
  runsAs: string | null;
}

export interface Handover {
  triggers: HandoverTrigger[];
  peopleWithoutAgent: { id: number; name: string }[];
}
