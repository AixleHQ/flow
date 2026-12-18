import { Head, Link, router, usePage } from '@inertiajs/react';
import { Anchor, Badge, Button, Card, Group, Stack, Text, Tooltip } from '@mantine/core';
import { IconChartBar, IconCheck, IconLayoutKanban, IconLock, IconPlayerPlay } from '@tabler/icons-react';
import { useId, type ReactNode } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { useCanWrite } from 'shared/lib/hooks/useCanWrite';
import { type PausedTour, useProductTour } from 'shared/lib/productTour';
import { companyGettingStartedBuildWithAiPath, mcpProfilePath, profilePath, templatesPath } from 'shared/routes';
import { PageHeader } from 'shared/ui/PageHeader';
import type { SharedProps } from 'shared/ui/types';

import {
  BuildIllustration,
  ConnectIllustration,
  TemplatesIllustration,
  TourIllustration,
} from './components/Illustrations';
import classes from './GettingStartedPage.module.css';

interface GettingStartedPageProps extends SharedProps {
  helloFlowAvailable: boolean;
  helloFlowPath: string;
  hasProjects: boolean;
}

const NEEDS_AGENT = 'Connect an agent first';

const TOUR_TOPICS = [
  { icon: IconLayoutKanban, text: 'How work is organized in projects and boards' },
  { icon: IconPlayerPlay, text: 'How a workflow runs, step by step' },
  { icon: IconChartBar, text: 'Where to find runs, costs and history' },
];

interface StepCardProps {
  illustration: ReactNode;
  title: string;
  description: string;
  status?: ReactNode;
  /** `next`: the step to take now. `done`: finished, faded until hovered. `locked`: waits on another step. */
  state?: 'next' | 'done' | 'locked';
  children: ReactNode;
}

function StepCard({ illustration, title, description, status, state, children }: StepCardProps) {
  const titleId = useId();

  return (
    <Card
      component="section"
      aria-labelledby={titleId}
      withBorder
      radius="md"
      className={classes.card}
      // The theme sets the card's border colour inline; this hands it back to the stylesheet's states.
      style={{ borderColor: 'var(--step-card-border)' }}
      data-state={state}
    >
      <div className={classes.figure}>{illustration}</div>
      <Stack gap={8} className={classes.body}>
        <Group gap={10}>
          <Text component="h3" id={titleId} className={classes.title}>
            {title}
          </Text>
          {status}
        </Group>
        <Text className={classes.description}>{description}</Text>
        <Group gap={10} className={classes.actions}>
          {children}
        </Group>
      </Stack>
    </Card>
  );
}

/** A button that waits on a connected agent: disabled, with the reason on hover and beside it. */
function BlockedButton({ children }: { children: ReactNode }) {
  return (
    <Tooltip label={NEEDS_AGENT} withArrow>
      <span className={classes.blocked}>
        <Button variant="default" disabled>
          {children}
        </Button>
      </span>
    </Tooltip>
  );
}

function NeedsAgentHint({ children = NEEDS_AGENT }: { children?: ReactNode }) {
  return (
    <Text component="span" className={classes.hint}>
      <IconLock size={14} aria-hidden="true" />
      {children}
    </Text>
  );
}

function Section({ title, children }: { title: string; children: ReactNode }) {
  const headingId = useId();

  return (
    <section aria-labelledby={headingId} className={classes.section}>
      <Text component="h2" id={headingId} className={classes.sectionTitle}>
        {title}
      </Text>
      <Stack gap={12}>{children}</Stack>
    </section>
  );
}

function TourActions({
  paused,
  finished,
  onStart,
  onResume,
}: {
  paused: PausedTour | null;
  finished: boolean;
  onStart: () => void;
  onResume: () => void;
}) {
  if (!paused && finished) {
    return (
      <>
        <Badge color="green" variant="light" leftSection={<IconCheck size={12} />}>
          Completed
        </Badge>
        <Button variant="default" onClick={onStart}>
          Replay tour
        </Button>
      </>
    );
  }
  if (!paused) return <Button onClick={onStart}>Start tour</Button>;

  return (
    <>
      <Button onClick={onResume}>Continue tour</Button>
      <Text component="span" className={classes.hint}>
        Step {paused.step} of {paused.total}
      </Text>
      <Anchor component="button" type="button" className={classes.quietLink} onClick={onStart}>
        Start over
      </Anchor>
    </>
  );
}

function subtitle({ viewer, agent, hello }: { viewer: boolean; agent: boolean; hello: boolean }) {
  if (viewer) return 'Take a quick tour to see how your team runs AI workflows in Flow.';
  if (hello) {
    return agent
      ? 'Your agent is connected. Take a quick tour and run your first workflow: about 5 minutes, 3 of them while the agents work.'
      : 'Connect an agent, then take a quick tour. You’ll run your first workflow: about 5 minutes, 3 of them while the agents work.';
  }
  return agent
    ? 'Your agent is connected. Start from a template or build a workflow of your own.'
    : 'Connect an agent, then start from a template or build a workflow of your own.';
}

export default function GettingStartedPage() {
  const { currentUser, helloFlowAvailable } = usePage<GettingStartedPageProps>().props;
  const canWrite = useCanWrite();
  const { start, resume, dismiss, paused } = useProductTour();
  const agentConnected = (currentUser?.configuredAgents.length ?? 0) > 0;
  const variant = canWrite ? 'a' : 'b';
  const pausedHere = paused?.variant === variant ? paused : null;
  const tourState = currentUser?.productTour;
  const tourFinished = Boolean(variant === 'a' ? tourState?.aFinished : tourState?.bFinished);
  const firstName = currentUser?.name.trim().split(/\s+/)[0];

  const header = (
    <PageHeader
      title={firstName ? `Welcome to Flow, ${firstName}` : 'Welcome to Flow'}
      subtitle={subtitle({ viewer: !canWrite, agent: agentConnected, hello: helloFlowAvailable })}
      mb={28}
    />
  );

  const footer = (
    <Group justify="center" className={classes.footer}>
      <Anchor component="button" type="button" className={classes.quietLink} onClick={() => dismiss(variant)}>
        I’ll explore on my own
      </Anchor>
    </Group>
  );

  if (!canWrite) {
    return (
      <AuthLayout>
        <Head title="Getting started" />
        <div className={classes.page}>
          {header}
          <Section title="Explore">
            <StepCard
              illustration={<TourIllustration locked={false} runTip={false} />}
              title="Take the product tour"
              description="See how projects, workflows and runs fit together. 4 steps, about a minute."
            >
              <Stack gap={14} w="100%">
                <ul className={classes.topics}>
                  {TOUR_TOPICS.map(({ icon: Icon, text }) => (
                    <li key={text}>
                      <Icon size={14} aria-hidden="true" />
                      {text}
                    </li>
                  ))}
                </ul>
                <Group gap={10}>
                  <TourActions
                    paused={pausedHere}
                    finished={tourFinished}
                    onStart={() => start('b')}
                    onResume={resume}
                  />
                </Group>
              </Stack>
            </StepCard>
          </Section>
          {footer}
        </div>
      </AuthLayout>
    );
  }

  return (
    <AuthLayout>
      <Head title="Getting started" />
      <div className={classes.page}>
        {header}

        <Section title="Start here">
          <StepCard
            illustration={<ConnectIllustration connected={agentConnected} />}
            title="Connect an agent"
            description="Flow runs workflows through your AI agent, like Claude Code or Codex. Connect one to get started."
            state={agentConnected ? 'done' : 'next'}
            status={
              agentConnected && (
                <Badge color="green" variant="light" leftSection={<span className={classes.dot} />}>
                  Connected
                </Badge>
              )
            }
          >
            {agentConnected ? (
              <Anchor component={Link} href={profilePath()} className={classes.quietLink}>
                Manage agents
              </Anchor>
            ) : (
              <Button component={Link} href={profilePath()}>
                Connect agent
              </Button>
            )}
          </StepCard>
        </Section>

        <Section title="Then explore">
          {helloFlowAvailable && (
            <StepCard
              illustration={<TourIllustration locked={!agentConnected} />}
              title="Take the product tour"
              description="Set up a small assistant that researches a company and makes a one-page profile. 13 steps, about 5 minutes, 3 of them while the agents work."
              state={agentConnected ? undefined : 'locked'}
            >
              {agentConnected ? (
                <TourActions paused={pausedHere} finished={tourFinished} onStart={() => start('a')} onResume={resume} />
              ) : (
                <>
                  <BlockedButton>Start tour</BlockedButton>
                  <NeedsAgentHint />
                </>
              )}
            </StepCard>
          )}

          <StepCard
            illustration={<TemplatesIllustration />}
            title="Browse templates"
            description="Ready-made workflows shared by the community. Install one in a click."
            state={agentConnected ? undefined : 'locked'}
          >
            {agentConnected ? (
              <Button component={Link} href={templatesPath()} variant={helloFlowAvailable ? 'default' : 'filled'}>
                Browse templates
              </Button>
            ) : (
              <>
                <BlockedButton>Browse templates</BlockedButton>
                <NeedsAgentHint />
              </>
            )}
          </StepCard>

          <StepCard
            illustration={<BuildIllustration />}
            title="Build your own"
            description="Describe your process and let AI draft the workflow, or connect Flow to Claude or Cursor with Personal MCP."
          >
            {agentConnected ? (
              <Button variant="default" onClick={() => router.post(companyGettingStartedBuildWithAiPath())}>
                Build with AI
              </Button>
            ) : (
              <BlockedButton>Build with AI</BlockedButton>
            )}
            <Anchor component={Link} href={mcpProfilePath()} className={classes.link}>
              Set up Personal MCP
            </Anchor>
            {!agentConnected && <NeedsAgentHint>Build with AI needs a connected agent</NeedsAgentHint>}
          </StepCard>
        </Section>

        {footer}
      </div>
    </AuthLayout>
  );
}
