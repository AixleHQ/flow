import type { AwsOidcRolePicker, GoogleRolePicker } from '@/types/generated';

const AWS = 'aws:';
const GOOGLE = 'google:';

export const cloudRoleData = (awsRoles: AwsOidcRolePicker[], googleRoles: GoogleRolePicker[]) => [
  ...(awsRoles.length > 0
    ? [{ group: 'AWS', items: awsRoles.map((r) => ({ value: `${AWS}${r.id}`, label: `${r.name} (${r.accountId})` })) }]
    : []),
  ...(googleRoles.length > 0
    ? [
        {
          group: 'Google Cloud',
          items: googleRoles.map((r) => ({ value: `${GOOGLE}${r.id}`, label: `${r.name} (${r.accountEmail})` })),
        },
      ]
    : []),
];

export const cloudRoleValue = (awsRoleIds: number[], googleRoleIds: number[]) => [
  ...awsRoleIds.map((id) => `${AWS}${id}`),
  ...googleRoleIds.map((id) => `${GOOGLE}${id}`),
];

const idsWith = (values: string[], prefix: string) =>
  values.filter((v) => v.startsWith(prefix)).map((v) => Number(v.slice(prefix.length)));

export const splitCloudRoleValue = (values: string[]) => ({
  awsRoleIds: idsWith(values, AWS),
  googleRoleIds: idsWith(values, GOOGLE),
});
