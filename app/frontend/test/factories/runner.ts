import type IntegrationPicker from '@/types/generated/IntegrationPicker';
import type Runner from '@/types/generated/Runner';
import type RunnerBadge from '@/types/generated/RunnerBadge';
import type RunnerEnvironment from '@/types/generated/RunnerEnvironment';
import type RunnerSummary from '@/types/generated/RunnerSummary';

import type { JsonSchema, RunnerTypeOption } from 'shared/resources/runners/runnerConfig';

// The `: Runner` return annotation is the compile-time drift contract: if Typelizer
// regenerates Runner with a changed/added required field, this factory stops compiling.
export const buildRunner = (overrides: Partial<Runner> = {}): Runner => ({
  id: 1,
  name: 'build-box',
  projectId: null,
  integrationId: null,
  maxConcurrency: 2,
  maxEnvironments: null,
  statusReason: null,
  lastSeenAt: null,
  disabledAt: null,
  revokedAt: null,
  createdAt: '2026-10-01T00:00:00Z',
  updatedAt: '2026-10-01T00:00:00Z',
  runnerType: 'manual',
  status: 'pending',
  reusePolicy: 'reuse',
  scope: 'company',
  config: {},
  capabilities: { provisionable: false, rebuildable: false },
  createdByName: 'Ada',
  machines: null,
  integration: null,
  ...overrides,
});

// A runner as the pickers receive it (RunnerSummaryResource).
export const buildRunnerSummary = (overrides: Partial<RunnerSummary> = {}): RunnerSummary => ({
  id: 1,
  name: 'build-box',
  projectId: null,
  runnerType: 'manual',
  status: 'connected',
  deleted: false,
  operatedBy: 'Acme',
  ...overrides,
});

// A runner as the "Runs on" badge receives it on sessions and runs (RunnerBadgeResource).
export const buildRunnerBadge = (overrides: Partial<RunnerBadge> = {}): RunnerBadge => ({
  id: 1,
  name: 'build-box',
  runnerType: 'manual',
  deleted: false,
  ...overrides,
});

const ABSOLUTE_PATH: JsonSchema = { type: 'string', pattern: '^/' };

// Runners::ConfigSchema.for_type('manual') as the server sends it, keys verbatim.
export const MANUAL_CONFIG_SCHEMA: JsonSchema = {
  type: 'object',
  additionalProperties: false,
  properties: {
    auto_update: { type: 'boolean', default: true },
    container: {
      type: 'object',
      additionalProperties: false,
      properties: {
        image_override: { type: 'string', minLength: 1 },
        resources: {
          type: 'object',
          additionalProperties: false,
          properties: {
            cpus: { type: 'number', exclusiveMinimum: 0 },
            memory: { type: 'string', pattern: '^[0-9]+(\\.[0-9]+)?([kKmMgGtT]i?)?$' },
          },
        },
        workspace_volume: { type: 'boolean', default: true },
        cache_mounts: {
          type: 'array',
          items: {
            type: 'object',
            additionalProperties: false,
            required: ['target'],
            properties: {
              name: { type: 'string', pattern: '^[a-z0-9][a-z0-9_.-]*$' },
              host_path: ABSOLUTE_PATH,
              target: ABSOLUTE_PATH,
            },
            oneOf: [{ required: ['name'] }, { required: ['host_path'] }],
          },
          default: [],
        },
        home_mount: {
          type: ['object', 'null'],
          additionalProperties: false,
          properties: { path: ABSOLUTE_PATH, writable: { type: 'boolean', default: false } },
        },
        extra_mounts: {
          type: 'array',
          items: {
            type: 'object',
            additionalProperties: false,
            required: ['source', 'target'],
            properties: { source: ABSOLUTE_PATH, target: ABSOLUTE_PATH, writable: { type: 'boolean', default: false } },
          },
          default: [],
        },
        acknowledged_writable_mounts: { type: 'array', items: ABSOLUTE_PATH, default: [] },
        network: { enum: ['bridge', 'host'], default: 'bridge' },
        pid: { enum: ['private', 'host'], default: 'private' },
        allow_privileged_mounts: { type: 'boolean', default: false },
        docker_socket: { type: 'boolean', default: false },
      },
    },
  },
};

export const buildRunnerTypeOption = (overrides: Partial<RunnerTypeOption> = {}): RunnerTypeOption => ({
  runnerType: 'manual',
  configSchema: MANUAL_CONFIG_SCHEMA,
  capabilities: { provisionable: false, rebuildable: false },
  ...overrides,
});

// Runners::ConfigSchema.for_type('coder'): the container options, `execution_mode` and `host.agent_sudo`
// (runner-coder.md §7.1, runner-host-mode.md §3.1).
export const CODER_CONFIG_SCHEMA: JsonSchema = {
  type: 'object',
  additionalProperties: false,
  properties: {
    container: {
      type: 'object',
      additionalProperties: false,
      properties: {
        image_override: { type: 'string', minLength: 1 },
        network: { enum: ['bridge', 'host'], default: 'bridge' },
      },
    },
    execution_mode: { enum: ['container', 'host'], default: 'container' },
    host: {
      type: 'object',
      additionalProperties: false,
      properties: { agent_sudo: { type: 'boolean', default: false } },
    },
  },
};

export const buildCoderTypeOption = (overrides: Partial<RunnerTypeOption> = {}): RunnerTypeOption => ({
  runnerType: 'coder',
  configSchema: CODER_CONFIG_SCHEMA,
  capabilities: { provisionable: true, rebuildable: false },
  ...overrides,
});

export const buildIntegration = (overrides: Partial<IntegrationPicker> = {}): IntegrationPicker => ({
  id: 7,
  name: 'Coder (svc)',
  provider: 'coder',
  status: 'active',
  host: 'coder.example.com',
  machinePrefix: 'svc-runner',
  companyWide: false,
  ...overrides,
});

// An environment of a `coder` runner as the page lists it (RunnerEnvironmentResource).
export const buildRunnerEnvironment = (overrides: Partial<RunnerEnvironment> = {}): RunnerEnvironment => ({
  id: 11,
  key: 'coder-ab12cd34',
  stateReason: null,
  runnerVersion: '0.2.0',
  lastHeartbeatAt: '2026-12-01T10:00:00Z',
  createdAt: '2026-12-01T09:00:00Z',
  state: 'idle',
  busy: false,
  sessionId: null,
  sessionProjectId: null,
  workspaceUrl: 'https://coder.example.com/@svc/pool-ab12cd34',
  ...overrides,
});

// A coder runner, on its integration.
export const buildCoderRunner = (overrides: Partial<Runner> = {}): Runner =>
  buildRunner({
    id: 9,
    name: 'cloud-farm',
    runnerType: 'coder',
    reusePolicy: 'fresh',
    status: 'connected',
    integrationId: 7,
    integration: buildIntegration(),
    capabilities: { provisionable: true, rebuildable: false },
    machines: { busy: 1, total: 2 },
    ...overrides,
  });
