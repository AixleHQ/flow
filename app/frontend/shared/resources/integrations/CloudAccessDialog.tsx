import { Alert, Button, Group, Modal, Stack, Tabs, Text } from '@mantine/core';
import { IconAlertTriangle, IconBrandAws, IconBrandAzure } from '@tabler/icons-react';

import { IntegrationLogo } from 'shared/ui/IntegrationLogo';

import { AwsOidcPanel } from './AwsOidcPanel';
import { AzurePanel } from './AzurePanel';
import { CLOUD_ACCESS_NAME, type CloudAccessProps, type CloudTab, connectCloudAccess } from './cloudAccessActions';
import { GooglePanel } from './GooglePanel';

const CLOUD_NAMES: Record<CloudTab, string> = { aws: 'AWS', google: 'Google Cloud', azure: 'Azure' };

interface Props {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  cloudAccess: CloudAccessProps;
  tab: CloudTab;
  onTabChange: (tab: CloudTab) => void;
}

export function CloudAccessDialog({ opened, onClose, projectId, cloudAccess, tab, onTabChange }: Props) {
  const { connection } = cloudAccess;
  const canManage = !!cloudAccess.canManage;
  const showAzure = !connection || !!connection.azure;

  return (
    <Modal opened={opened} onClose={onClose} title={CLOUD_ACCESS_NAME} size="xl">
      <Stack gap="lg">
        <Text size="sm" c="dimmed">
          One issuer serves every cloud this project uses: trust it once in each cloud, then add the roles steps may
          use.
        </Text>

        {connection && connection.status !== 'active' && (
          <Alert color="yellow" icon={<IconAlertTriangle size={16} />} title="Disconnected">
            <Stack gap="xs" align="flex-start">
              <Text size="sm">
                AWS, Google Cloud and Azure refuse every token from this project, so sessions that use these roles fail.
              </Text>
              {canManage && (
                <Button size="xs" variant="light" onClick={() => connectCloudAccess(projectId)}>
                  Reconnect
                </Button>
              )}
            </Stack>
          </Alert>
        )}

        <Tabs value={tab} onChange={(value) => value && onTabChange(value as CloudTab)} keepMounted={false}>
          <Tabs.List mb="md">
            <Tabs.Tab value="aws" leftSection={<IconBrandAws size={16} />}>
              AWS
            </Tabs.Tab>
            <Tabs.Tab value="google" leftSection={<IntegrationLogo provider="google" />}>
              Google Cloud
            </Tabs.Tab>
            {showAzure && (
              <Tabs.Tab value="azure" leftSection={<IconBrandAzure size={16} />}>
                Azure
              </Tabs.Tab>
            )}
          </Tabs.List>
          {connection ? (
            <>
              <Tabs.Panel value="aws">
                <AwsOidcPanel projectId={projectId} connection={connection.aws} canManage={canManage} />
              </Tabs.Panel>
              <Tabs.Panel value="google">
                <GooglePanel projectId={projectId} connection={connection.google} canManage={canManage} />
              </Tabs.Panel>
              {connection.azure && (
                <Tabs.Panel value="azure">
                  <AzurePanel projectId={projectId} connection={connection.azure} canManage={canManage} />
                </Tabs.Panel>
              )}
            </>
          ) : (
            <Tabs.Panel value={tab}>
              <Stack gap="xs" align="flex-start">
                <Text size="sm" fw={600}>
                  Create this project&apos;s issuer
                </Text>
                <Text size="sm">
                  {CLOUD_NAMES[tab]} trusts an issuer URL that Flow creates for this project, and the trust setup on
                  this tab starts from it. Nothing is connected until you create it.
                </Text>
                {canManage && <Button onClick={() => connectCloudAccess(projectId)}>Create issuer</Button>}
              </Stack>
            </Tabs.Panel>
          )}
        </Tabs>

        <Group justify="flex-end">
          <Button variant="default" onClick={onClose}>
            Close
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}
