import type { AwsOidcRolePicker, AzureRolePicker, GoogleRolePicker } from '@/types/generated';

const AWS = 'aws:';
const GOOGLE = 'google:';
const AZURE = 'azure:';

export interface CloudRolePickers {
  awsRoles: AwsOidcRolePicker[];
  googleRoles: GoogleRolePicker[];
  azureRoles: AzureRolePicker[];
}

export interface CloudRoleIds {
  awsRoleIds: number[];
  googleRoleIds: number[];
  azureRoleIds: number[];
}

const group = <T extends { id: number }>(name: string, prefix: string, roles: T[], label: (role: T) => string) =>
  roles.length > 0 ? [{ group: name, items: roles.map((r) => ({ value: `${prefix}${r.id}`, label: label(r) })) }] : [];

export const hasCloudRoles = ({ awsRoles, googleRoles, azureRoles }: CloudRolePickers) =>
  awsRoles.length > 0 || googleRoles.length > 0 || azureRoles.length > 0;

export const cloudRoleData = ({ awsRoles, googleRoles, azureRoles }: CloudRolePickers) => [
  ...group('AWS', AWS, awsRoles, (r) => `${r.name} (${r.accountId})`),
  ...group('Google Cloud', GOOGLE, googleRoles, (r) => `${r.name} (${r.accountEmail})`),
  ...group('Azure', AZURE, azureRoles, (r) => `${r.name} (${r.clientId})`),
];

export const cloudRoleValue = ({ awsRoleIds, googleRoleIds, azureRoleIds }: CloudRoleIds) => [
  ...awsRoleIds.map((id) => `${AWS}${id}`),
  ...googleRoleIds.map((id) => `${GOOGLE}${id}`),
  ...azureRoleIds.map((id) => `${AZURE}${id}`),
];

const idsWith = (values: string[], prefix: string) =>
  values.filter((v) => v.startsWith(prefix)).map((v) => Number(v.slice(prefix.length)));

export const splitCloudRoleValue = (values: string[]): CloudRoleIds => ({
  awsRoleIds: idsWith(values, AWS),
  googleRoleIds: idsWith(values, GOOGLE),
  azureRoleIds: idsWith(values, AZURE),
});
