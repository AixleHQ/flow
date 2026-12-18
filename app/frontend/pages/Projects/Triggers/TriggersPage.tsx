import { Head, usePage } from '@inertiajs/react';

import type { Project } from '@/types/generated';

import type { TrackerOption } from 'shared/resources/triggers/trackerTrigger';
import { TriggersContent } from 'shared/resources/triggers/TriggersContent';
import type {
  ChatProviderOption,
  TriggerColumnOption,
  TriggerRepository,
  TriggerWorkflowOption,
} from 'shared/resources/triggers/types';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

interface Props {
  project: Project;
  workflows: TriggerWorkflowOption[];
  boardColumns: TriggerColumnOption[];
  trackers: TrackerOption[];
  triggerRepositories?: TriggerRepository[];
  chatProviders?: ChatProviderOption[];
  emailTriggersAvailable?: boolean;
  [key: string]: unknown;
}

function triggerToOpen(search: string): { kind: string; id: number } | null {
  const match = /^([a-z_]+):(\d+)$/.exec(new URLSearchParams(search).get('edit') ?? '');
  return match ? { kind: match[1], id: Number(match[2]) } : null;
}

const TriggersPage = () => {
  const { project, workflows, boardColumns, trackers, triggerRepositories, chatProviders, emailTriggersAvailable } =
    usePage<Props>().props;

  return (
    <>
      <Head title={`Triggers — ${project.name}`} />
      <TriggersContent
        projectId={project.id}
        workflows={workflows}
        columns={boardColumns}
        trackers={trackers}
        repositories={triggerRepositories ?? []}
        chatProviders={chatProviders ?? []}
        emailTriggersAvailable={emailTriggersAvailable ?? false}
        projectName={project.name}
        openTrigger={triggerToOpen(window.location.search)}
      />
    </>
  );
};

setPageLayout(TriggersPage, persistentProjectLayout);

export default TriggersPage;
