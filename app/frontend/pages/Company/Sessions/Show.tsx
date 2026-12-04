import { Head, usePage } from '@inertiajs/react';

import { AuthLayout } from 'layouts/AuthLayout';
import type TerminalSession from 'types/generated/TerminalSession';

import { SessionShowContent } from 'shared/components/SessionShowContent/SessionShowContent';
import type { AdmissionWait } from 'shared/lib/launchStatus';
import { companySessionArtifactsPath, companySessionsPath } from 'shared/routes';
import type { AddWorkers } from 'shared/ui/AddWorkersPrompt';

interface Props {
  session: TerminalSession;
  cableStream: string;
  admissionWait?: AdmissionWait | null;
  addWorkers?: AddWorkers | null;
}

const SessionShowPage = () => {
  const { session, cableStream, admissionWait, addWorkers } = usePage<{ props: Props }>().props as unknown as Props;

  return (
    <AuthLayout noPadding>
      <Head title="Session" />
      <SessionShowContent
        session={session}
        cableStream={cableStream}
        admissionWait={admissionWait}
        addWorkers={addWorkers}
        context={{
          backPath: companySessionsPath(),
          backLabel: 'Sessions & Runs',
          // Company-level session creation was removed; omit newSessionPath to hide the "New Session" button.
          artifactsPath: companySessionArtifactsPath(session.id),
        }}
      />
    </AuthLayout>
  );
};

export default SessionShowPage;
