import type Notification from '@/types/generated/Notification';

// The `: Notification` return annotation is the drift contract with NotificationResource.
export const buildNotification = (overrides: Partial<Notification> = {}): Notification => ({
  id: 1,
  kind: 'run.failed.mine',
  count: 1,
  lastOccurredAt: new Date().toISOString(),
  projectId: 3,
  companyId: 1,
  category: 'runs',
  kindLabel: 'A run failed',
  tone: 'danger',
  icon: 'x',
  title: [
    { text: 'Deploy', strong: true },
    { text: ' failed', strong: false },
  ],
  meta: ['Web', 'Run #42'],
  actionLabel: undefined,
  targetPath: '/company/test-company/projects/3/workflow_runs/42',
  unread: true,
  resolved: false,
  needsAction: false,
  projectName: 'Web',
  companyName: 'Test Company',
  highlights: [],
  ...overrides,
});
