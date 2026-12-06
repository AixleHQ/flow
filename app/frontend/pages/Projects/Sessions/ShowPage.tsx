import { Head, usePage } from '@inertiajs/react';

import type TerminalSession from 'types/generated/TerminalSession';

import {
  SessionShowContent,
  type SessionWorkflowContext,
} from 'shared/components/SessionShowContent/SessionShowContent';
import type { AdmissionWait } from 'shared/lib/launchStatus';
import {
  companyProjectSessionArtifactsPath,
  companyProjectSessionsPath,
  newCompanyProjectSessionPath,
} from 'shared/routes';
import type { AddWorkers } from 'shared/ui/AddWorkersPrompt';

import { persistentProjectLayoutNoPadding, setPageLayout } from '../ProjectLayout';

interface Props {
  project: { id: number; name: string };
  session: TerminalSession;
  workflowContext: SessionWorkflowContext | null;
  cableStream: string;
  admissionWait?: AdmissionWait | null;
  addWorkers?: AddWorkers | null;
}

const ProjectSessionShowPage = () => {
  const { project, session, workflowContext, cableStream, admissionWait, addWorkers } = usePage<{ props: Props }>()
    .props as unknown as Props;

  return (
    <>
      <Head title={`Session #${session.id} — ${project.name}`} />
      <SessionShowContent
        session={session}
        cableStream={cableStream}
        workflowContext={workflowContext}
        admissionWait={admissionWait}
        addWorkers={addWorkers}
        context={{
          backPath: companyProjectSessionsPath(project.id),
          newSessionPath: newCompanyProjectSessionPath(project.id),
          artifactsPath: companyProjectSessionArtifactsPath(project.id, session.id),
        }}
      />
    </>
  );
};

setPageLayout(ProjectSessionShowPage, persistentProjectLayoutNoPadding);

export default ProjectSessionShowPage;
