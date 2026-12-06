import { router } from '@inertiajs/react';
import { Text } from '@mantine/core';
import { modals } from '@mantine/modals';

import { connectCompanyProjectCloudAccessPath, disconnectCompanyProjectCloudAccessPath } from 'shared/routes';

import type { AwsOidcConnection } from './awsOidcActions';
import { issuerHostPath } from './awsOidcTrustPolicy';
import type { AzureConnection } from './azureActions';
import type { GoogleConnection } from './googleActions';

export const CLOUD_ACCESS_NAME = 'Cloud access (OIDC)';

export type CloudTab = 'aws' | 'google' | 'azure';

export interface CloudAccessConnection {
  id: number;
  status: 'active' | 'inactive' | 'error';
  issuerUrl: string;
  aws: AwsOidcConnection;
  google: GoogleConnection;
  // Optional for one release: during a rolling deploy a pod still on the previous version renders
  // the page without it. Make it required once every pod serves it.
  azure?: AzureConnection;
}

export interface CloudAccessProps {
  canManage?: boolean;
  connection?: CloudAccessConnection | null;
}

export const connectCloudAccess = (projectId: number, onConnected?: () => void) =>
  router.post(connectCompanyProjectCloudAccessPath(projectId), {}, { preserveScroll: true, onSuccess: onConnected });

export const confirmCloudAccessDisconnect = (projectId: number) =>
  modals.openConfirmModal({
    title: `Disconnect ${CLOUD_ACCESS_NAME}`,
    children: (
      <Text size="sm">
        AWS, Google Cloud and Azure refuse every token from this project until you reconnect, so steps that use these
        roles fail. The roles stay here, and what you set up in each cloud stays there.
      </Text>
    ),
    labels: { confirm: 'Disconnect', cancel: 'Cancel' },
    confirmProps: { color: 'red' },
    onConfirm: () => router.delete(disconnectCompanyProjectCloudAccessPath(projectId), { preserveScroll: true }),
  });

const roleCount = (count: number) => `${count} ${count === 1 ? 'role' : 'roles'}`;

export const cloudAccessSummary = (connection: CloudAccessConnection) => {
  const roles = [
    `AWS · ${roleCount(connection.aws.roles.length)}`,
    `Google Cloud · ${roleCount(connection.google.roles.length)}`,
    ...(connection.azure ? [`Azure · ${roleCount(connection.azure.roles.length)}`] : []),
  ].join(' · ');
  return connection.status === 'active'
    ? `${issuerHostPath(connection.issuerUrl)} · ${roles}`
    : `Disconnected: clouds refuse its tokens · ${roles}`;
};

export const defaultCloudTab = (connection: CloudAccessConnection): CloudTab => {
  if (connection.aws.roles.length > 0) return 'aws';
  if (connection.google.roles.length > 0) return 'google';
  if (connection.azure && connection.azure.roles.length > 0) return 'azure';
  return 'aws';
};
