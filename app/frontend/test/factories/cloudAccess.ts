import type { CloudAccessConnection, CloudAccessProps } from 'shared/resources/integrations/cloudAccessActions';

import { buildAwsOidcConnection } from './awsOidc';
import { buildAzureConnection } from './azure';
import { buildGoogleConnection } from './google';

export const buildCloudAccessConnection = (overrides: Partial<CloudAccessConnection> = {}): CloudAccessConnection => {
  const status = overrides.status ?? 'active';
  return {
    id: 9,
    status,
    issuerUrl: 'https://flow.example.com/oidc/9fK2abc',
    aws: buildAwsOidcConnection({ status }),
    google: buildGoogleConnection({ status }),
    azure: buildAzureConnection({ status }),
    ...overrides,
  };
};

export const buildCloudAccessProps = (overrides: Partial<CloudAccessProps> = {}): CloudAccessProps => ({
  canManage: true,
  connection: buildCloudAccessConnection(),
  ...overrides,
});
