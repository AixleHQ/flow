import { Head, usePage } from '@inertiajs/react';

import type { Agent, Project } from '@/types/generated';

import { AgentsContent } from 'shared/resources/agents/AgentsContent';
import { companyProjectAgentsPath } from 'shared/routes';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

type Props = {
  project: Project;
  agents: Agent[];
  archivedAgents: Agent[];
};

const AgentsPage = () => {
  const { project, agents, archivedAgents } = usePage<Props>().props;

  return (
    <>
      <Head title={`Agents — ${project.name}`} />
      <AgentsContent
        agents={agents}
        archivedAgents={archivedAgents}
        projectId={project.id}
        basePath={companyProjectAgentsPath(project.id)}
        title="Project Agents"
        subtitle="Manage project-specific agent configurations."
      />
    </>
  );
};

setPageLayout(AgentsPage, persistentProjectLayout);

export default AgentsPage;
