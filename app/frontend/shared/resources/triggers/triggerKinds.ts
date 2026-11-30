import {
  companyProjectIntegrationsPath,
  companyProjectRepositoriesPath,
  companyProjectTrackersPath,
} from 'shared/routes';

import { isAttached, type TrackerOption } from './trackerTrigger';
import type { ChatProviderOption, TriggerRepository } from './types';

export type TriggerKind = 'column' | 'schedule' | 'chat' | 'webhook' | 'tracker' | 'pull_request';

export interface TriggerKindBlocker {
  action: string;
  page: string;
  href: string;
}

export const blockerText = (blocker: TriggerKindBlocker) => `${blocker.action} on the ${blocker.page} page.`;

export interface TriggerKindOption {
  kind: TriggerKind;
  label: string;
  description: string;
  blocker: TriggerKindBlocker | null;
}

interface ProjectSources {
  trackers: TrackerOption[];
  repositories: TriggerRepository[];
  chatProviders: ChatProviderOption[];
}

// Every kind is listed, so people see what a trigger can listen to; the ones the project
// cannot use yet carry what to connect, and where.
export function triggerKindOptions(
  projectId: number,
  { trackers, repositories, chatProviders }: ProjectSources,
): TriggerKindOption[] {
  return [
    {
      kind: 'column',
      label: 'Task enters column',
      description: 'When a board task moves into a chosen column',
      blocker: null,
    },
    { kind: 'schedule', label: 'On schedule', description: 'On a recurring cron timer', blocker: null },
    {
      kind: 'chat',
      label: 'Chat message',
      description: 'When someone mentions the bot in Slack or Teams',
      blocker:
        chatProviders.length > 0
          ? null
          : {
              action: 'Connect Slack or Microsoft Teams',
              page: 'Integrations',
              href: companyProjectIntegrationsPath(projectId),
            },
    },
    {
      kind: 'webhook',
      label: 'Incoming webhook',
      description: 'When an authenticated request arrives',
      blocker: null,
    },
    {
      kind: 'tracker',
      label: 'Task tracker event',
      description: 'When an issue is created, moves to a status or gets a comment',
      blocker: trackers.some(isAttached)
        ? null
        : {
            action: 'Add a tracker from Jira, Linear, YouTrack, Azure DevOps, GitHub or GitLab',
            page: 'Trackers',
            href: companyProjectTrackersPath(projectId),
          },
    },
    {
      kind: 'pull_request',
      label: 'Pull request',
      description: 'When a review is submitted or a comment is added on a pull request',
      blocker:
        repositories.length > 0
          ? null
          : {
              action: 'Add a repository from GitHub, GitLab, Bitbucket or Azure DevOps',
              page: 'Repositories',
              href: companyProjectRepositoriesPath(projectId),
            },
    },
  ];
}
