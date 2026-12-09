import type { AgencyPageProps, AgencyShared } from 'layouts/AgencyLayout';

import { buildSharedProps } from './sharedProps';

export const buildAgencyShared = (overrides: Partial<AgencyShared> = {}): AgencyShared => ({
  id: 7,
  slug: 'northwind',
  name: 'Northwind Partners',
  state: 'active',
  role: 'admin',
  canManage: true,
  ...overrides,
});

export const buildAgencyPageProps = (overrides: Partial<AgencyShared> = {}): AgencyPageProps => ({
  ...buildSharedProps(),
  agency: buildAgencyShared(overrides),
});
