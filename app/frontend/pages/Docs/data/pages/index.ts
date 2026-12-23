import agentCapabilities from './agent-capabilities.md?raw';
import agents from './agents.md?raw';
import aiBuilder from './ai-builder.md?raw';
import analytics from './analytics.md?raw';
import apiGuide from './api-guide.md?raw';
import assets from './assets.md?raw';
import awsMarketplaceBilling from './aws-marketplace-billing.md?raw';
import aws from './aws.md?raw';
import azureDevops from './azure-devops.md?raw';
import azure from './azure.md?raw';
import bitbucket from './bitbucket.md?raw';
import board from './board.md?raw';
import changelogProductAreas from './changelog-product-areas.md?raw';
import cliRef from './cli-ref.md?raw';
import cloudAccess from './cloud-access.md?raw';
import coder from './coder.md?raw';
import companyWorkspace from './company-workspace.md?raw';
import configSchema from './config-schema.md?raw';
import configuration from './configuration.md?raw';
import configuringSso from './configuring-sso.md?raw';
import connectingAgents from './connecting-agents.md?raw';
import emailTriggers from './email-triggers.md?raw';
import examples from './examples.md?raw';
import gettingStarted from './getting-started.md?raw';
import github from './github.md?raw';
import gitlab from './gitlab.md?raw';
import googleWorkspace from './google-workspace.md?raw';
import google from './google.md?raw';
import integrations from './integrations.md?raw';
import jira from './jira.md?raw';
import linear from './linear.md?raw';
import mcp from './mcp.md?raw';
import notifications from './notifications.md?raw';
import pagesGuide from './pages.md?raw';
import partnerAgencies from './partner-agencies.md?raw';
import peopleAndAccess from './people-and-access.md?raw';
import personas from './personas.md?raw';
import plansAndLimits from './plans-and-limits.md?raw';
import projectHome from './project-home.md?raw';
import projectTeams from './project-teams.md?raw';
import promptGuide from './prompt-guide.md?raw';
import quickStart from './quick-start.md?raw';
import reference from './reference.md?raw';
import repositories from './repositories.md?raw';
import runners from './runners.md?raw';
import runningWorkflows from './running-workflows.md?raw';
import runtimes from './runtimes.md?raw';
import secrets from './secrets.md?raw';
import sessionQueues from './session-queues.md?raw';
import sessionsAndRuns from './sessions-and-runs.md?raw';
import signingIn from './signing-in.md?raw';
import slack from './slack.md?raw';
import startingWork from './starting-work.md?raw';
import tasks from './tasks.md?raw';
import teams from './teams.md?raw';
import templates from './templates.md?raw';
import tools from './tools.md?raw';
import trackers from './trackers.md?raw';
import triggersAndGates from './triggers-and-gates.md?raw';
import userGuideOutline from './user-guide-outline.md?raw';
import userGuide from './user-guide.md?raw';
import usingFlow from './using-flow.md?raw';
import workflows from './workflows.md?raw';
import youtrack from './youtrack.md?raw';

export interface TocItem {
  id: string;
  text: string;
  level: 2 | 3;
}

export interface DocPage {
  title: string;
  section: string;
  content: string;
}

function extractToc(markdown: string): TocItem[] {
  const toc: TocItem[] = [];
  const lines = markdown.split('\n');
  for (const line of lines) {
    const h2 = line.match(/^## (.+)$/);
    const h3 = line.match(/^### (.+)$/);
    if (h2) {
      const text = h2[1].trim();
      toc.push({ id: slugify(text), text, level: 2 });
    } else if (h3) {
      const text = h3[1].trim();
      toc.push({ id: slugify(text), text, level: 3 });
    }
  }
  return toc;
}

function slugify(text: string): string {
  return text
    .toLowerCase()
    .replace(/[^a-z0-9\s-]/g, '')
    .replace(/\s+/g, '-')
    .replace(/-+/g, '-');
}

export const DOC_PAGES: Record<string, DocPage & { toc: TocItem[] }> = {
  'using-flow': {
    title: 'What Flow is',
    section: 'Using Flow',
    content: usingFlow,
    toc: extractToc(usingFlow),
  },
  'getting-started': {
    title: 'Getting started',
    section: 'Using Flow',
    content: gettingStarted,
    toc: extractToc(gettingStarted),
  },
  'connecting-agents': {
    title: 'Connecting an agent',
    section: 'Using Flow',
    content: connectingAgents,
    toc: extractToc(connectingAgents),
  },
  'project-home': {
    title: 'Project home & settings',
    section: 'Using Flow',
    content: projectHome,
    toc: extractToc(projectHome),
  },
  tasks: {
    title: 'Tasks & the board',
    section: 'Using Flow',
    content: tasks,
    toc: extractToc(tasks),
  },
  'running-workflows': {
    title: 'Building workflows',
    section: 'Using Flow',
    content: runningWorkflows,
    toc: extractToc(runningWorkflows),
  },
  'starting-work': {
    title: 'Triggers & gates',
    section: 'Using Flow',
    content: startingWork,
    toc: extractToc(startingWork),
  },
  'session-queues': {
    title: 'Session queues',
    section: 'Using Flow',
    content: sessionQueues,
    toc: extractToc(sessionQueues),
  },
  'plans-and-limits': {
    title: 'Plans & limits',
    section: 'Using Flow',
    content: plansAndLimits,
    toc: extractToc(plansAndLimits),
  },
  'aws-marketplace-billing': {
    title: 'AWS Marketplace billing',
    section: 'Using Flow',
    content: awsMarketplaceBilling,
    toc: extractToc(awsMarketplaceBilling),
  },
  'sessions-and-runs': {
    title: 'Sessions & Runs',
    section: 'Using Flow',
    content: sessionsAndRuns,
    toc: extractToc(sessionsAndRuns),
  },
  assets: {
    title: 'Assets',
    section: 'Using Flow',
    content: assets,
    toc: extractToc(assets),
  },
  personas: {
    title: 'Agent personas',
    section: 'Using Flow',
    content: personas,
    toc: extractToc(personas),
  },
  'agent-capabilities': {
    title: 'Wrappers, Skills & Connectors',
    section: 'Using Flow',
    content: agentCapabilities,
    toc: extractToc(agentCapabilities),
  },
  repositories: {
    title: 'Repositories & Integrations',
    section: 'Using Flow',
    content: repositories,
    toc: extractToc(repositories),
  },
  'ai-builder': {
    title: 'AI Builder',
    section: 'Using Flow',
    content: aiBuilder,
    toc: extractToc(aiBuilder),
  },
  'people-and-access': {
    title: 'Team & access',
    section: 'Using Flow',
    content: peopleAndAccess,
    toc: extractToc(peopleAndAccess),
  },
  'project-teams': {
    title: 'Project teams',
    section: 'Using Flow',
    content: projectTeams,
    toc: extractToc(projectTeams),
  },
  notifications: {
    title: 'Inbox & notifications',
    section: 'Using Flow',
    content: notifications,
    toc: extractToc(notifications),
  },
  'signing-in': {
    title: 'Signing in & SSO',
    section: 'Using Flow',
    content: signingIn,
    toc: extractToc(signingIn),
  },
  secrets: {
    title: 'Secrets & Variables',
    section: 'Using Flow',
    content: secrets,
    toc: extractToc(secrets),
  },
  templates: {
    title: 'Templates',
    section: 'Using Flow',
    content: templates,
    toc: extractToc(templates),
  },
  analytics: {
    title: 'Analytics & cost',
    section: 'Using Flow',
    content: analytics,
    toc: extractToc(analytics),
  },
  'company-workspace': {
    title: 'Company workspace',
    section: 'Using Flow',
    content: companyWorkspace,
    toc: extractToc(companyWorkspace),
  },
  examples: {
    title: 'Worked examples',
    section: 'Using Flow',
    content: examples,
    toc: extractToc(examples),
  },
  'user-guide': {
    title: 'User Guide',
    section: 'User guide',
    content: userGuide,
    toc: extractToc(userGuide),
  },
  'quick-start': {
    title: 'Quick start',
    section: 'User guide',
    content: quickStart,
    toc: extractToc(quickStart),
  },
  agents: {
    title: 'Agents',
    section: 'User guide',
    content: agents,
    toc: extractToc(agents),
  },
  runners: {
    title: 'Runners',
    section: 'User guide',
    content: runners,
    toc: extractToc(runners),
  },
  runtimes: {
    title: 'Runtimes',
    section: 'User guide',
    content: runtimes,
    toc: extractToc(runtimes),
  },
  tools: {
    title: 'Tools',
    section: 'User guide',
    content: tools,
    toc: extractToc(tools),
  },
  mcp: {
    title: 'MCP servers',
    section: 'User guide',
    content: mcp,
    toc: extractToc(mcp),
  },
  board: {
    title: 'Board',
    section: 'User guide',
    content: board,
    toc: extractToc(board),
  },
  workflows: {
    title: 'Workflows',
    section: 'User guide',
    content: workflows,
    toc: extractToc(workflows),
  },
  'prompt-guide': {
    title: 'Prompt guide',
    section: 'User guide',
    content: promptGuide,
    toc: extractToc(promptGuide),
  },
  'triggers-and-gates': {
    title: 'Triggers and Gates',
    section: 'User guide',
    content: triggersAndGates,
    toc: extractToc(triggersAndGates),
  },
  'email-triggers': {
    title: 'Email triggers',
    section: 'User guide',
    content: emailTriggers,
    toc: extractToc(emailTriggers),
  },
  integrations: {
    title: 'Integrations',
    section: 'User guide',
    content: integrations,
    toc: extractToc(integrations),
  },
  github: {
    title: 'GitHub',
    section: 'User guide',
    content: github,
    toc: extractToc(github),
  },
  gitlab: {
    title: 'GitLab',
    section: 'User guide',
    content: gitlab,
    toc: extractToc(gitlab),
  },
  bitbucket: {
    title: 'Bitbucket',
    section: 'User guide',
    content: bitbucket,
    toc: extractToc(bitbucket),
  },
  'azure-devops': {
    title: 'Azure DevOps',
    section: 'User guide',
    content: azureDevops,
    toc: extractToc(azureDevops),
  },
  jira: {
    title: 'Jira',
    section: 'User guide',
    content: jira,
    toc: extractToc(jira),
  },
  linear: {
    title: 'Linear',
    section: 'User guide',
    content: linear,
    toc: extractToc(linear),
  },
  youtrack: {
    title: 'YouTrack',
    section: 'User guide',
    content: youtrack,
    toc: extractToc(youtrack),
  },
  trackers: {
    title: 'Trackers',
    section: 'User guide',
    content: trackers,
    toc: extractToc(trackers),
  },
  pages: {
    title: 'Pages and reviews',
    section: 'User guide',
    content: pagesGuide,
    toc: extractToc(pagesGuide),
  },
  'partner-agencies': {
    title: 'Partner agencies',
    section: 'User guide',
    content: partnerAgencies,
    toc: extractToc(partnerAgencies),
  },
  slack: {
    title: 'Slack',
    section: 'User guide',
    content: slack,
    toc: extractToc(slack),
  },
  teams: {
    title: 'Microsoft Teams',
    section: 'User guide',
    content: teams,
    toc: extractToc(teams),
  },
  coder: {
    title: 'Coder',
    section: 'User guide',
    content: coder,
    toc: extractToc(coder),
  },
  'cloud-access': {
    title: 'Cloud access (OIDC)',
    section: 'User guide',
    content: cloudAccess,
    toc: extractToc(cloudAccess),
  },
  aws: {
    title: 'Cloud access: AWS',
    section: 'User guide',
    content: aws,
    toc: extractToc(aws),
  },
  google: {
    title: 'Cloud access: Google Cloud',
    section: 'User guide',
    content: google,
    toc: extractToc(google),
  },
  'google-workspace': {
    title: 'Google Workspace: your mail, calendar and meetings',
    section: 'User guide',
    content: googleWorkspace,
    toc: extractToc(googleWorkspace),
  },
  azure: {
    title: 'Cloud access: Azure',
    section: 'User guide',
    content: azure,
    toc: extractToc(azure),
  },
  configuration: {
    title: 'Configuration',
    section: 'User guide',
    content: configuration,
    toc: extractToc(configuration),
  },
  reference: {
    title: 'Reference',
    section: 'Reference',
    content: reference,
    toc: extractToc(reference),
  },
  'cli-ref': {
    title: 'CLI reference',
    section: 'Reference',
    content: cliRef,
    toc: extractToc(cliRef),
  },
  'api-guide': {
    title: 'API',
    section: 'Reference',
    content: apiGuide,
    toc: extractToc(apiGuide),
  },
  'configuring-sso': {
    title: 'Configuring sign-in methods',
    section: 'User guide',
    content: configuringSso,
    toc: extractToc(configuringSso),
  },
  'config-schema': {
    title: 'Configuration reference',
    section: 'Reference',
    content: configSchema,
    toc: extractToc(configSchema),
  },
  'user-guide-outline': {
    title: 'User guide outline',
    section: 'Product',
    content: userGuideOutline,
    toc: extractToc(userGuideOutline),
  },
  'changelog-product-areas': {
    title: 'Changelog product areas',
    section: 'Product',
    content: changelogProductAreas,
    toc: extractToc(changelogProductAreas),
  },
};

export function getDocPage(slug: string): (DocPage & { toc: TocItem[] }) | null {
  // Case-insensitive lookup
  const normalized = slug.toLowerCase();
  return DOC_PAGES[normalized] ?? null;
}
