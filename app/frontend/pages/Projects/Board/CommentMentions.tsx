import { router } from '@inertiajs/react';
import { Box, Button, Text } from '@mantine/core';
import { IconAt, IconCheck } from '@tabler/icons-react';
import { type ComponentPropsWithoutRef, useMemo, useState } from 'react';
import Markdown, { defaultUrlTransform, type ExtraProps } from 'react-markdown';
import remarkGfm from 'remark-gfm';

import type TaskComment from 'types/generated/TaskComment';
import type TaskCommentMention from 'types/generated/TaskCommentMention';

import { apiMutate } from 'shared/lib/apiFetch';
import { keepMentionHrefs, mentionsAsLinks, parseMentionHref } from 'shared/lib/mentions';
import { apiV1ProjectTaskMentionPath } from 'shared/routes';
import { MarkdownLink } from 'shared/ui/MarkdownLink';

import type { BoardTeam } from './assignee';
import styles from './BoardPage.module.css';
import { jsonHeaders } from './types';

const urlTransform = keepMentionHrefs(defaultUrlTransform);

function mentionLink(mentions: TaskCommentMention[]) {
  return function MentionLink(props: ComponentPropsWithoutRef<'a'> & ExtraProps) {
    const target = parseMentionHref(props.href);
    if (!target) return <MarkdownLink {...props} />;

    const mention = mentions.find(
      (m) => m.kind === target.kind && (target.kind === 'team' ? m.teamId : m.userId) === target.id,
    );
    // A name the server did not take (not on the project, or the author) stays text.
    if (!mention) return <>@{props.children}</>;
    return <span className={styles.mention}>@{mention.name}</span>;
  };
}

/** A comment's markdown, its @mentions drawn as names. */
export function CommentMarkdown({ comment }: { comment: TaskComment }) {
  const components = useMemo(() => ({ a: mentionLink(comment.mentions) }), [comment.mentions]);
  return (
    <Markdown remarkPlugins={[remarkGfm]} components={components} urlTransform={urlTransform}>
      {mentionsAsLinks(comment.body)}
    </Markdown>
  );
}

function canAnswer(mention: TaskCommentMention, comment: TaskComment, userId: number, teams: BoardTeam[]) {
  if (comment.authorId === userId || mention.userId === userId) return true;
  return teams.some((team) => team.id === mention.teamId && (team.memberIds ?? []).includes(userId));
}

function answeredLine(mention: TaskCommentMention) {
  const by = mention.resolvedByName;
  if (!by) return 'answered';
  if (mention.kind === 'user' && by === mention.name) return 'answered';
  return mention.kind === 'team' ? `answered by ${by}` : `marked answered by ${by}`;
}

/** Who a comment asks, and whether they have answered: the questions a status report lists. */
export function CommentQuestions({
  comment,
  projectId,
  taskId,
  currentUserId,
  teams,
  canWrite,
}: {
  comment: TaskComment;
  projectId: number;
  taskId: number;
  currentUserId: number;
  teams: BoardTeam[];
  /** A viewer changes nothing, this included. */
  canWrite: boolean;
}) {
  const [saving, setSaving] = useState<number | null>(null);
  if (comment.mentions.length === 0) return null;

  const markAnswered = async (mention: TaskCommentMention) => {
    setSaving(mention.id);
    const saved = await apiMutate(
      apiV1ProjectTaskMentionPath(projectId, taskId, mention.id),
      { method: 'PATCH', headers: jsonHeaders, body: JSON.stringify({}) },
      'Could not mark it answered',
    );
    setSaving(null);
    if (saved) router.reload({ only: ['task_comments'] });
  };

  return (
    <Box className={styles.questions}>
      {comment.mentions.map((mention) =>
        mention.resolvedAt ? (
          <Box key={mention.id} className={styles.question} data-answered>
            <IconCheck size={13} aria-hidden />
            <Text span inherit>
              <strong>{mention.name}</strong> {answeredLine(mention)}
            </Text>
          </Box>
        ) : (
          <Box key={mention.id} className={styles.question}>
            <IconAt size={13} aria-hidden />
            <Text span inherit>
              Waiting on <strong>{mention.name}</strong>
            </Text>
            {canWrite && canAnswer(mention, comment, currentUserId, teams) && (
              <Button
                size="compact-xs"
                variant="subtle"
                color="gray"
                loading={saving === mention.id}
                onClick={() => markAnswered(mention)}
              >
                Mark answered
              </Button>
            )}
          </Box>
        ),
      )}
    </Box>
  );
}
