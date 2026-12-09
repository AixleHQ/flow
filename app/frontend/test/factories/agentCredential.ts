import type { AgentCredential } from '@/types/generated';

export const buildAgentCredential = (overrides: Partial<AgentCredential> = {}): AgentCredential => ({
  id: 100,
  agentType: 'claude_code',
  configKeys: [],
  defaultModel: null,
  lastUsedAt: null,
  expiresAt: null,
  loginExpiresAt: null,
  signedInAt: null,
  connectionStatus: 'active',
  refreshError: null,
  reauthRequired: false,
  launchable: true,
  quotaExhaustedUntil: null,
  createdAt: '2026-01-02T00:00:00Z',
  updatedAt: '2026-01-02T00:00:00Z',
  ...overrides,
});
