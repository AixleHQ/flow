import type { AgentType } from 'shared/ui';

export interface RuntimeAgent {
  type: AgentType;
  name: string;
  description: string;
}
