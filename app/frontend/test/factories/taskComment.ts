import type TaskComment from '@/types/generated/TaskComment';
import type TaskCommentMention from '@/types/generated/TaskCommentMention';

// The `: TaskComment` return annotation is the compile-time drift contract: if Typelizer
// regenerates TaskComment with a changed/added required field, this factory stops compiling.
export const buildTaskComment = (overrides: Partial<TaskComment> = {}): TaskComment => ({
  id: 9,
  body: 'Looks good to me',
  authorId: 1,
  authorType: 'human',
  tags: null,
  createdAt: '2026-01-02T00:00:00Z',
  parentId: null,
  // optional (?) computed attribute — realistic value, no compile-time guarantee
  authorName: 'Dana Scout',
  mentions: [],
  ...overrides,
});

export const buildTaskCommentMention = (overrides: Partial<TaskCommentMention> = {}): TaskCommentMention => ({
  id: 31,
  kind: 'user',
  userId: 2,
  teamId: null,
  name: 'Ana Ruiz',
  resolvedAt: null,
  resolvedByName: null,
  ...overrides,
});
