import type { TemplateDetail, TemplateSummary } from 'pages/Templates/types';

export const buildTemplateSummary = (overrides: Partial<TemplateSummary> = {}): TemplateSummary => ({
  identifier: 'acme/dev-team-sdlc',
  namespace: 'acme',
  slug: 'dev-team-sdlc',
  publisher: { name: 'acme', displayName: 'Acme Corp', url: null, verified: false },
  name: 'Dev team SDLC',
  summary: 'Board, agents and a delivery workflow for a code repository.',
  kind: 'project',
  version: 3,
  commitSha: 'a'.repeat(40),
  categories: ['engineering'],
  installCount: 12,
  requires: { integrations: ['github'], repositories: [{ key: 'app_repo' }], secrets: [{ name: 'SENTRY_TOKEN' }] },
  includes: { columns: 4, agents: 1, workflows: 1, steps: 2 },
  source: 'community',
  publishedBy: null,
  publishedAt: null,
  ...overrides,
});

export const buildCompanyTemplate = (overrides: Partial<TemplateSummary> = {}): TemplateSummary =>
  buildTemplateSummary({
    identifier: 'company--acme/weekly-digest',
    namespace: 'company--acme',
    slug: 'weekly-digest',
    publisher: { name: 'company--acme', displayName: 'Acme', url: null, verified: false },
    name: 'Weekly digest',
    summary: 'Sums up the tasks of the week.',
    kind: 'workflow',
    version: 1,
    commitSha: 'company-0123456789ab',
    installCount: 0,
    requires: { integrations: ['slack'], repositories: [], secrets: [] },
    includes: { agents: 1, workflows: 1, steps: 1 },
    source: 'company',
    publishedBy: 'Dana Reyes',
    publishedAt: '2026-10-19T08:00:00Z',
    ...overrides,
  });

export const buildTemplateDetail = (overrides: Partial<TemplateDetail> = {}): TemplateDetail => ({
  ...buildTemplateSummary(),
  readme: '# Dev team SDLC',
  setup: 'Connect GitHub first.',
  inputs: [{ key: 'default_branch', label: 'Default branch', type: 'string', default: 'main' }],
  contents: {
    agents: ['architect'],
    skills: [{ name: 'code-review', fromRegistry: true }],
    tools: [{ name: 'run_tests', platform: false, image: 'ghcr.io/acme/runner@sha256:aaa' }],
    mcpServers: [{ name: 'Sentry', connector: false, builtIn: false }],
    assets: [],
    workflows: [{ name: 'Delivery', steps: ['Tech design', 'Implement'] }],
    triggers: [{ kind: 'column', workflow: 'delivery', column: 'design' }],
    variables: ['SENTRY_ORG'],
  },
  boardColumns: ['Backlog', 'Tech Design', 'Done'],
  revoked: false,
  revocationReason: null,
  runsThirdPartyImages: true,
  ...overrides,
});
