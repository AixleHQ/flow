import type { CurrentUser, Features, Project } from '@/types/generated';

export type AgentType =
  'codex' | 'cursor_cli' | 'antigravity_cli' | 'claude_code' | 'grok' | 'kiro_cli' | 'copilot_cli' | 'opencode';
/** Runtimes Flow no longer offers: only past sessions, runs and usage still carry them. */
export type RetiredAgentType = 'gemini_cli';
export type UserRole = 'employee' | 'admin' | 'super_admin' | 'viewer' | 'owner';

// Both lists are kept here by hand (agentRuntimes.ts and the role labels are keyed by them), while
// the server's own lists — CompanyMembership::AVAILABLE_AGENTS and the membership roles — reach the
// generated types. These stop tsc the moment the two differ, e.g. a runtime added on the server only.
type SameUnion<A, B> = [A] extends [B] ? ([B] extends [A] ? true : false) : false;
type Expect<T extends true> = T;
export type AgentTypeMatchesServer = Expect<SameUnion<AgentType, NonNullable<CurrentUser['defaultAgentRuntime']>>>;
export type UserRoleMatchesServer = Expect<SameUnion<UserRole, NonNullable<CurrentUser['currentRole']>>>;

export interface ProjectPermissions {
  canExecute: boolean;
  canManage: boolean;
  canManageCompany?: boolean;
}

export type SharedProject = Pick<Project, 'id' | 'name' | 'slug' | 'state' | 'favorite'>;

/** The agency whose console the page belongs to (Web::Agency::ApplicationController). */
export interface SidebarAgency {
  slug: string;
  name: string;
  state: 'active' | 'suspended' | 'terminated';
}

export interface SharedSettings {
  env: string;
  domain: string;
  githubAppSlug: string | null;
  appVersion: string | null;
  sentryFrontendDsn: string | null;
  sentryTracesSampleRate?: number;
  /** False for a company whose session recordings were turned off; optional, as an older pod does not send it. */
  sentryReplay?: boolean;
  /** Optional: a page served by an older pod does not send it. */
  selfServeSignup?: boolean;
  /** Whether /legal publishes anything here: where we host only. Optional: a page served by an older pod does not send it. */
  legalPages?: boolean;
  feedbackEnabled?: boolean;
  /** Company → Workers and the waiting signals: where we host only. Optional: a page served by an older pod does not send it. */
  workersPage?: boolean;
  /** Partner agencies: where we host only. Optional: a page served by an older pod does not send it. */
  agencies?: boolean;
  /** Company → Pages: a pages domain is configured and the person is the company's own, not an agency's. Optional: a page served by an older pod does not send it. */
  companyPages?: boolean;
}

export interface SharedPermissions {
  isAdmin: boolean;
  canManageMembers: boolean;
  isClientAdmin?: boolean;
  /** An admin who also holds billing, workers, sign-in and the other owners. Optional: a page served by an older pod does not send it. */
  isOwner?: boolean;
  canManageProjects: boolean;
  /** False for a viewer. Optional: a page served by an older pod does not send it. */
  canWrite?: boolean;
  /** An owner, where we host. Optional: a page served by an older pod does not send it. */
  canManageBilling?: boolean;
  /** Whether the Billing tab is offered at all. Wider than managing it: a workspace AWS bills reads that page but changes nothing there. */
  canViewBilling?: boolean;
  /** Whether the person may add a card or pay an invoice: not a viewer, not an agency's person. Optional: a page served by an older pod does not send it. */
  canPayBilling?: boolean;
}

/**
 * Where a workspace's billing stands. A blocked one carries why, which decides what
 * undoes it: a card for a spent trial (`allowance`) or an ended subscription, the open
 * invoice for a failed payment.
 */
export type BillingStatus = 'trialing' | 'active' | 'cancelling' | 'allowance' | 'canceled' | 'payment_failed';

/** Sent only while a workspace is on the free trial, or once it has ended. */
export interface SharedTrial {
  state: 'trialing' | 'blocked';
  /** Optional: a page served by an older pod does not send it. */
  status?: BillingStatus;
  /** How long the trial is, in days. */
  days: number;
  /** Days left, counting a part of a day as one. */
  daysLeft: number;
  /** The trial's last day, as `YYYY-MM-DD` (UTC). */
  lastDay: string;
  /** False where this installation has no payment provider configured. */
  canPay: boolean;
}

/**
 * Sent only to a workspace AWS Marketplace bills, and only while it is stopped.
 * There is no allowance here and no card to add: the subscription is managed in
 * the buyer's own AWS account.
 */
export interface SharedMarketplace {
  status?: BillingStatus | 'awaiting_subscription';
  /** The listing's page in AWS Marketplace, where an ended subscription is taken out again. */
  listingUrl?: string;
}

/**
 * Whether product analytics runs for this page. The server decides
 * (Analytics.enabled_for?): `enabled: false` loads nothing at all.
 */
export type SharedAnalytics = { enabled: false } | SharedAnalyticsConfig;

export interface SharedAnalyticsConfig {
  enabled: true;
  key: string;
  host: string;
  /** False on pages whose URL is a credential: nothing is sent there. */
  capture: boolean;
  /** Whether this session may be recorded: the current Terms of Use accepted. */
  record: boolean;
  distinctId: string | null;
  signupDate: string | null;
  /** Company-level properties every event carries (company_id, billing_status, …). */
  context: Record<string, string | number | boolean>;
}

export interface SharedProps {
  currentUser: CurrentUser | null;
  // Most flash entries are strings (notice/alert). `needs_setup` is a list of
  // "what was not copied / needs setup" messages surfaced after a catalog copy.
  flash: Record<string, string | string[] | undefined>;
  projects?: SharedProject[];
  permissions?: SharedPermissions;
  settings: SharedSettings;
  trial?: SharedTrial | null;
  /**
   * Server-resolved `client: true` flags (FeaturesResource, which Typelizer turns into `Features`); read them with
   * useFeatureFlag. Partial and optional: a page served by an older pod may not send it, or not know a flag yet.
   */
  features?: Partial<Features>;
  marketplace?: SharedMarketplace | null;
  /** The signed-in person's Inbox: unread count (capped at 100) and its live stream. */
  inbox?: SharedInbox;
  /** A project page's Pages and Reviews entries: shown while pages are on, with the open reviews. */
  projectPages?: { available: boolean; openReviews: number };
  analytics?: SharedAnalytics | null;
  [key: string]: unknown;
}

export interface SharedInbox {
  unreadCount: number;
  stream: string;
}
