import { Button } from '@mantine/core';
import { IconPlug } from '@tabler/icons-react';
import type { ReactNode } from 'react';

import { AgentLogo } from 'shared/ui/sessions';

import classes from './AgentRuntimes.module.css';
import type { RuntimeAgent } from './types';

interface AgentRuntimeIdleRowProps {
  agent: RuntimeAgent;
  billing?: ReactNode;
  onConnect: () => void;
}

export function AgentRuntimeIdleRow({ agent, billing, onConnect }: AgentRuntimeIdleRowProps) {
  return (
    <div className={`${classes.row} ${classes.rowIdle}`}>
      <span className={classes.logo}>
        <AgentLogo agentType={agent.type} size={20} />
      </span>
      <div className={classes.info}>
        <div className={classes.name}>{agent.name}</div>
        <div className={classes.meta}>{agent.description}</div>
        {billing && <div className={classes.billing}>{billing}</div>}
      </div>
      <div className={classes.trail}>
        <Button
          className={classes.action}
          size="xs"
          variant="light"
          leftSection={<IconPlug size={13} aria-hidden />}
          aria-label={`Connect ${agent.name}`}
          onClick={onConnect}
        >
          Connect
        </Button>
      </div>
    </div>
  );
}
