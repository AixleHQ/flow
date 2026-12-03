import type { TrackerPicker } from '@/types/generated';

export const buildTrackerPicker = (overrides: Partial<TrackerPicker> = {}): TrackerPicker => ({
  id: 1,
  handle: 'boards',
  name: 'Customer Platform',
  provider: 'azure_devops',
  externalProject: 'Customer Platform',
  primary: false,
  access: 'read_write',
  status: 'active',
  hostsRepository: false,
  mentionsRecognized: true,
  ...overrides,
});
