import type { AttachmentSource } from './types';

export const SOURCE_LABELS: Record<AttachmentSource, string> = {
  proposed_by_agency: 'Proposed by you',
  requested_by_agency: 'Accepted your request',
  operator: 'Attached by Aixle',
};
