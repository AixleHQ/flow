import { Anchor } from '@mantine/core';
import { IconExternalLink } from '@tabler/icons-react';

import { AGENT_RUNTIMES } from '../agentRuntimes';
import type { AgentType } from '../types';

/** The agent's section of the guide: its heading is the runtime's product name. */
export function loginGuidePath(agentType: AgentType): string {
  return `/docs/connecting-agents#${AGENT_RUNTIMES[agentType].productName.toLowerCase().replace(/\s+/g, '-')}`;
}

// A new tab: leaving the page ends the login it links from.
export function LoginGuideLink({ agentType }: { agentType: AgentType }) {
  return (
    <Anchor
      href={loginGuidePath(agentType)}
      target="_blank"
      rel="noopener noreferrer"
      size="sm"
      fw={500}
      style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}
    >
      Need help? See how to sign in
      <IconExternalLink size={14} aria-hidden />
    </Anchor>
  );
}
