import { Button, Code, CopyButton, Group, Radio, Stack, Switch, Text } from '@mantine/core';
import { useEffect, useState } from 'react';

import { postJson } from './azureDevopsShared';

interface Props {
  basePath: string;
  organization: string;
  clientId: string;
  disabled?: boolean;
  onError: (message: string | null) => void;
}

// The script a customer's Azure DevOps administrator runs to let their own Entra
// app into the organization and the projects it names. Running it again with more
// project names is how such an app reaches more projects.
export const AzureDevopsSetupScript = ({ basePath, organization, clientId, disabled, onError }: Props) => {
  const [flavor, setFlavor] = useState<'contributors' | 'custom'>('contributors');
  const [serviceHooks, setServiceHooks] = useState(true);
  const [script, setScript] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => setScript(null), [organization, clientId]);

  const generate = async () => {
    onError(null);
    setBusy(true);
    try {
      const result = await postJson(`${basePath}/azure_devops_federated_script`, {
        organization: organization.trim(),
        client_id: clientId.trim(),
        flavor,
        service_hooks: serviceHooks,
      });
      setScript(result.script as string);
    } catch (e) {
      onError(e instanceof Error ? e.message : 'Azure DevOps rejected the request');
    } finally {
      setBusy(false);
    }
  };

  return (
    <Stack gap="xs">
      <Radio.Group
        label="Permissions to grant"
        value={flavor}
        onChange={(value) => {
          setFlavor(value as 'contributors' | 'custom');
          setScript(null);
        }}
      >
        <Stack gap="xs" mt="xs">
          <Radio
            value="contributors"
            label="Contributors group (Recommended)"
            description="Basic access and the project's Contributors group. Not the Azure RBAC Contributor role."
          />
          <Radio
            value="custom"
            label="Only what Aixle needs"
            description="Repos (read, contribute, create branch, contribute to pull requests), Boards (view and edit work items), Pipelines (view builds)."
          />
        </Stack>
      </Radio.Group>
      <Switch
        checked={serviceHooks}
        onChange={(e) => {
          setServiceHooks(e.currentTarget.checked);
          setScript(null);
        }}
        label="Service Hooks permission"
        description="View and edit subscriptions. Only needed for instant CI gates and Boards triggers."
      />
      <Group>
        <Button variant="default" onClick={generate} loading={busy} disabled={disabled}>
          Show setup script
        </Button>
      </Group>
      {script && (
        <>
          <Code block>{script}</Code>
          <CopyButton value={script}>
            {({ copied, copy }) => (
              <Button variant="subtle" size="compact-sm" onClick={copy}>
                {copied ? 'Copied' : 'Copy script'}
              </Button>
            )}
          </CopyButton>
          <Text size="sm" c="dimmed">
            Run it after <Code>az login</Code>, naming the projects:{' '}
            <Code>./aixle-azure-devops.sh &quot;Project A&quot;</Code>. Pushing a branch can start your pipelines; your
            branch policies and environment approvals apply to Aixle exactly as they do to any developer.
          </Text>
        </>
      )}
    </Stack>
  );
};
