import { Anchor, Box, Button, Group, Modal, Stack, Text } from '@mantine/core';
import { IconArrowRight } from '@tabler/icons-react';
import { Fragment } from 'react';

import { docsPath } from 'shared/routes';

import classes from './productTour.module.css';
import type { TourModalKind } from './tours';

const LOOP: { label: string; note: string }[] = [
  { label: 'Board', note: 'you added a card' },
  { label: 'Trigger', note: 'you switched it on' },
  { label: 'Workflow', note: 'research, then lay out' },
  { label: 'Agents', note: 'one step each' },
  { label: 'Result', note: 'back on the card' },
];

interface TourModalProps {
  kind: TourModalKind;
  title: string;
  body: string;
  progress: string;
  onNext: () => void;
  onPause: () => void;
  onFinish: () => void;
  onTemplates: () => void;
  onBuildWithAi: () => void;
  onPersonalMcp: () => void;
}

/** The tour's welcome and closing dialogs: they carry more than a popover next to an element can. */
export function TourModal({
  kind,
  title,
  body,
  progress,
  onNext,
  onPause,
  onFinish,
  onTemplates,
  onBuildWithAi,
  onPersonalMcp,
}: TourModalProps) {
  const recap = kind === 'recap';

  return (
    <Modal
      opened
      onClose={recap ? onFinish : onPause}
      centered
      size={recap ? 'xl' : 'lg'}
      closeButtonProps={{ 'aria-label': recap ? 'Finish tour' : 'Pause tour' }}
      title={
        <Group gap="xs">
          <Text fw={700} size="lg">
            {title}
          </Text>
          <Text size="xs" c="dimmed">
            {progress}
          </Text>
        </Group>
      }
    >
      <Stack gap="lg">
        {recap && (
          <Group gap={6} wrap="nowrap" className={classes.loop} aria-label="How Flow works">
            {LOOP.map((part, index) => (
              <Fragment key={part.label}>
                {index > 0 && <IconArrowRight size={16} className={classes.loopArrow} aria-hidden />}
                <Box className={classes.loopPart}>
                  <Text size="sm" fw={600}>
                    {part.label}
                  </Text>
                  <Text size="xs" c="dimmed">
                    {part.note}
                  </Text>
                </Box>
              </Fragment>
            ))}
          </Group>
        )}

        <Text size="sm">{body}</Text>

        {recap ? (
          <Stack gap="sm">
            <NextPath
              label="Install another template"
              hint="Pick a ready-made project for a real process, such as a dev pipeline or a security audit."
              onClick={onTemplates}
            />
            <NextPath
              label="Build with AI"
              hint="Describe your process in plain words. AI drafts the board, agents and workflow for you."
              onClick={onBuildWithAi}
            />
            <NextPath
              label="Set up Personal MCP"
              hint="Work with Flow from the AI agent you already use: Claude Code, Codex or Cursor. Connect it once in your profile, and it can build and run workflows and manage tasks for you, with exactly your access."
              onClick={onPersonalMcp}
            />
            <Text size="sm" c="dimmed">
              Want the details?{' '}
              <Anchor href={docsPath()} target="_blank" rel="noopener noreferrer" onClick={onFinish}>
                Read the docs
              </Anchor>
            </Text>
          </Stack>
        ) : (
          <Group justify="flex-end">
            <Button variant="subtle" onClick={onPause}>
              Skip tour
            </Button>
            <Button onClick={onNext}>Show me</Button>
          </Group>
        )}
      </Stack>
    </Modal>
  );
}

function NextPath({ label, hint, onClick }: { label: string; hint: string; onClick: () => void }) {
  return (
    <Group wrap="nowrap" align="flex-start" gap="md">
      <Button variant="default" onClick={onClick} miw={210}>
        {label}
      </Button>
      <Text size="sm" c="dimmed">
        {hint}
      </Text>
    </Group>
  );
}
