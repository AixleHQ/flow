import { Center, Loader } from '@mantine/core';
import { useState } from 'react';

import { SessionNewForm } from 'shared/components/SessionNewForm';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companyProjectSessionPath, companyProjectSessionsPath } from 'shared/routes';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';

import { useCreateOptions } from './useCreateOptions';

interface Props {
  projectId: number;
  opened: boolean;
  onClose: () => void;
}

/**
 * New Session as a 460px right drawer, so starting a session no longer means
 * leaving the list you started from. The full page at /sessions/new still
 * exists for deep links and renders the same form.
 */
export function NewSessionDrawer({ projectId, opened, onClose }: Props) {
  const options = useCreateOptions(opened);
  const [formState, setFormState] = useState({ dirty: false, saving: false });
  const requestClose = useUnsavedChanges({ opened, ...formState, onClose });

  return (
    <ResourceDrawer opened={opened} onClose={requestClose} title="New session" bare>
      {options ? (
        <SessionNewForm
          layout="drawer"
          onStateChange={setFormState}
          projectId={projectId}
          agentModels={options.agentModels}
          agents={options.agents}
          tools={options.tools}
          toolGroups={options.toolGroups}
          skills={options.skills}
          mcpServers={options.mcpServers}
          repositories={options.repositories}
          assets={options.assets}
          configItems={options.configItems}
          integrations={options.integrations}
          defaultIntegrationIds={options.defaultIntegrationIds}
          trackers={options.trackers}
          defaultTrackerIds={options.defaultTrackerIds}
          pages={options.pages}
          runners={options.runners}
          costHint={options.costHint}
          onCreatedPath={(sessionId, id) => companyProjectSessionPath(id, sessionId)}
          fallbackPath={companyProjectSessionsPath(projectId)}
        />
      ) : (
        <Center h={200}>
          <Loader size="sm" />
        </Center>
      )}
    </ResourceDrawer>
  );
}
