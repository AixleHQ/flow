import type CompanySharedPage from '@/types/generated/CompanySharedPage';
import type Page from '@/types/generated/Page';
import type PageMessage from '@/types/generated/PageMessage';
import type PageReview from '@/types/generated/PageReview';
import type PageReviewSubmission from '@/types/generated/PageReviewSubmission';
import type PageVersion from '@/types/generated/PageVersion';

// The return-type annotations are the compile-time drift contract: if Typelizer regenerates
// one of these types with a changed or added required field, its factory stops compiling.
export const buildPage = (overrides: Partial<Page> = {}): Page => ({
  id: 31,
  publicId: 'abc123def456',
  title: 'Pricing page draft',
  state: 'enabled',
  chatEnabled: true,
  brief: 'A pricing page for the sales team to discuss with clients',
  suspendAfterMinutes: null,
  latestVersion: 2,
  conversationNumber: 1,
  setupStepId: 501,
  sharedWithCompany: false,
  passwordAccess: true,
  url: 'https://abc123def456.pages.test/',
  expiresAt: '2099-01-01T00:00:00Z',
  takenDownAt: null,
  chatStatus: 'ready',
  waiting: 0,
  pausedReason: null,
  ownerName: 'Dana Kim',
  setupStepName: 'Design › Draw the page',
  setupWorkflowId: 41,
  currentSessionId: 9001,
  boardTaskNumber: null,
  openReviewId: null,
  live: true,
  app: false,
  appGeneration: 0,
  appAvailable: false,
  updatedAt: '2026-12-01T10:00:00Z',
  ...overrides,
});

export const buildCompanySharedPage = (overrides: Partial<CompanySharedPage> = {}): CompanySharedPage => ({
  id: 31,
  title: 'Factory report',
  brief: 'What the Factory shipped this week',
  latestVersion: 3,
  projectName: 'Factory',
  updatedAt: '2026-12-01T10:00:00Z',
  unavailableReason: null,
  ...overrides,
});

export const buildPageMessage = (overrides: Partial<PageMessage> = {}): PageMessage => ({
  id: 1,
  n: 1,
  role: 'visitor',
  authorName: 'Ivan',
  body: 'Can the table be shorter?',
  via: 'page',
  state: 'answered',
  canvasVersion: null,
  conversation: 1,
  text: 'Can the table be shorter?',
  replyToN: null,
  notes: [],
  verified: false,
  createdAt: '2026-12-01T10:00:00Z',
  ...overrides,
});

export const buildPageVersion = (overrides: Partial<PageVersion> = {}): PageVersion => ({
  number: 1,
  source: 'agent',
  byteSize: 2048,
  fileCount: 1,
  createdAt: '2026-12-01T10:00:00Z',
  ...overrides,
});

export const buildPageReview = (overrides: Partial<PageReview> = {}): PageReview => ({
  id: 71,
  mode: 'gated',
  state: 'open',
  verdict: null,
  note: null,
  pageVersion: 2,
  pageId: 31,
  pagePublicId: 'abc123def456',
  pageTitle: 'Pricing page draft',
  sessionId: 9001,
  stepName: 'Draw the page',
  workflowRunId: 610,
  boardTaskNumber: 12,
  boardTaskTitle: 'New pricing',
  requestedByName: 'Dana Kim',
  closedByName: null,
  closedReason: null,
  closedAt: null,
  gated: true,
  onPass: null,
  onFail: null,
  submissionsCount: 0,
  createdAt: '2026-12-01T10:00:00Z',
  ...overrides,
});

export const buildPageReviewSubmission = (overrides: Partial<PageReviewSubmission> = {}): PageReviewSubmission => ({
  id: 81,
  reviewerName: 'Olga',
  verified: true,
  verdict: 'none',
  note: null,
  via: 'flow',
  notes: [],
  createdAt: '2026-12-01T11:00:00Z',
  pageVersion: 2,
  delivery: null,
  deliveredAt: null,
  ...overrides,
});
