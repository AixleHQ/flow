import {
  Button,
  Checkbox,
  Code,
  CopyButton,
  Group,
  MultiSelect,
  Select,
  SimpleGrid,
  Stack,
  Text,
  TextInput,
} from '@mantine/core';
import { IconCheck, IconCopy } from '@tabler/icons-react';
import { useState } from 'react';

import { HINT_BELOW } from './formHints';
import type { GoogleConnection } from './googleActions';
import {
  isPoolOrProviderId,
  isProjectNumber,
  isServiceAccountEmail,
  parseProvider,
  permissionCommand,
  providerResource,
  setupCommands,
} from './googleTrust';
import { RolePermissions } from './RolePermissions';

const NEW_ROLE = 'new';

interface Props {
  projectId: number;
  connection: GoogleConnection;
}

export function GoogleSetupPanel({ projectId, connection }: Props) {
  const { roles, workflows } = connection;
  const [roleKey, setRoleKey] = useState(() => (roles[0] ? String(roles[0].id) : NEW_ROLE));
  const [projectNumber, setProjectNumber] = useState('');
  const [poolId, setPoolId] = useState(`flow-p${projectId}`);
  const [providerId, setProviderId] = useState('flow');
  const [serviceAccountEmail, setServiceAccountEmail] = useState('');
  const [limit, setLimit] = useState(false);
  const [workflowIds, setWorkflowIds] = useState<string[]>([]);
  const [allowDrafts, setAllowDrafts] = useState(false);

  const role = roles.find((r) => String(r.id) === roleKey) ?? null;
  const parts = role
    ? parseProvider(role.workloadIdentityProvider)
    : { projectNumber: projectNumber.trim(), poolId: poolId.trim(), providerId: providerId.trim() };
  const account = role ? role.serviceAccountEmail : serviceAccountEmail.trim();
  const ready =
    !!parts &&
    isProjectNumber(parts.projectNumber) &&
    isPoolOrProviderId(parts.poolId) &&
    isPoolOrProviderId(parts.providerId) &&
    isServiceAccountEmail(account);
  const commands =
    ready && parts
      ? setupCommands({
          ...parts,
          issuerUrl: connection.issuerUrl,
          attributeMapping: connection.attributeMapping,
          serviceAccountEmail: account,
          verifySubject: connection.verifySubject,
          displayName: `Aixle Flow project ${projectId}`,
          workflowIds: limit ? workflowIds.map(Number) : [],
          allowDrafts,
        })
      : null;

  return (
    <Stack gap="sm">
      <Text size="sm" c="dimmed">
        Run these in Cloud Shell, or with gcloud as someone who can create Workload Identity pools and change the
        service account&apos;s IAM policy. Use a pool for this integration only. Which sessions get the role is decided
        by attaching it in the workflow builder. A new binding takes about two minutes to apply.
      </Text>
      <Select
        label="Role"
        data={[
          ...roles.map((r) => ({ value: String(r.id), label: r.name })),
          { value: NEW_ROLE, label: 'A role not added yet' },
        ]}
        value={role ? roleKey : NEW_ROLE}
        onChange={(value) => setRoleKey(value ?? NEW_ROLE)}
        allowDeselect={false}
      />
      {!role && (
        <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="sm">
          <TextInput
            label="Project number"
            inputWrapperOrder={HINT_BELOW}
            description="The Google Cloud project that holds the pool and the service account."
            placeholder="123456789012"
            value={projectNumber}
            onChange={(e) => setProjectNumber(e.currentTarget.value)}
            error={projectNumber.trim() && !isProjectNumber(projectNumber.trim()) ? 'Enter the project number' : null}
          />
          <TextInput
            label="Service account email"
            inputWrapperOrder={HINT_BELOW}
            placeholder="reports-agent@acme.iam.gserviceaccount.com"
            value={serviceAccountEmail}
            onChange={(e) => setServiceAccountEmail(e.currentTarget.value)}
            error={
              serviceAccountEmail.trim() && !isServiceAccountEmail(serviceAccountEmail.trim())
                ? 'Enter a service account email ending in .iam.gserviceaccount.com'
                : null
            }
          />
          <TextInput
            label="Pool ID"
            inputWrapperOrder={HINT_BELOW}
            value={poolId}
            onChange={(e) => setPoolId(e.currentTarget.value)}
            error={
              poolId.trim() && !isPoolOrProviderId(poolId.trim()) ? '4 to 32 lowercase letters, digits, dashes' : null
            }
          />
          <TextInput
            label="Provider ID"
            inputWrapperOrder={HINT_BELOW}
            value={providerId}
            onChange={(e) => setProviderId(e.currentTarget.value)}
            error={
              providerId.trim() && !isPoolOrProviderId(providerId.trim())
                ? '4 to 32 lowercase letters, digits, dashes'
                : null
            }
          />
        </SimpleGrid>
      )}
      <Checkbox
        label="Only specific workflows"
        description="Bind the service account to the picked workflows instead of every workflow of the project."
        checked={limit}
        onChange={(e) => setLimit(e.currentTarget.checked)}
      />
      {limit && (
        <MultiSelect
          label="Workflows"
          placeholder={workflowIds.length ? undefined : 'Pick the workflows whose sessions use this role'}
          data={workflows.map((w) => ({ value: String(w.id), label: w.name }))}
          value={workflowIds}
          onChange={setWorkflowIds}
          searchable
          nothingFoundMessage="No workflows"
        />
      )}
      <Checkbox
        label="Allow draft test runs"
        description="Test runs of unsaved workflow drafts can use the role too."
        checked={allowDrafts}
        onChange={(e) => setAllowDrafts(e.currentTarget.checked)}
      />
      {commands && parts ? (
        <>
          {!role && (
            <Text size="sm">
              Then add the role here with the provider{' '}
              <Text span ff="monospace" size="sm" style={{ wordBreak: 'break-all' }}>
                {providerResource(parts)}
              </Text>
              .
            </Text>
          )}
          <Code block aria-label="Setup commands">
            {commands}
          </Code>
          <Group justify="flex-end">
            <CopyButton value={commands}>
              {({ copied, copy }) => (
                <Button
                  size="xs"
                  variant="light"
                  leftSection={copied ? <IconCheck size={14} /> : <IconCopy size={14} />}
                  onClick={copy}
                >
                  {copied ? 'Copied' : 'Copy commands'}
                </Button>
              )}
            </CopyButton>
          </Group>
        </>
      ) : (
        <Text size="sm" c="dimmed">
          Enter the project number and the service account to see the commands.
        </Text>
      )}
      <RolePermissions
        trust="binding"
        cloud="Google Cloud"
        label={`Permission command for ${role?.name ?? 'the new role'}`}
        command={permissionCommand(
          isServiceAccountEmail(account) ? account : '<SERVICE_ACCOUNT>@<PROJECT_ID>.iam.gserviceaccount.com',
        )}
      >
        <Text size="sm" c="dimmed">
          Docs, Sheets, Drive folders and calendars are shared with{' '}
          {isServiceAccountEmail(account) ? account.toLowerCase() : "the account's email"} like with a person. The
          role&apos;s scopes in Flow also limit which APIs a token reaches.
        </Text>
      </RolePermissions>
    </Stack>
  );
}
