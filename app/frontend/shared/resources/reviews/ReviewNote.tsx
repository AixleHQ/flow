import type { ComponentPropsWithoutRef } from 'react';
import Markdown, { type ExtraProps } from 'react-markdown';
import rehypeSanitize, { defaultSchema } from 'rehype-sanitize';
import remarkGfm from 'remark-gfm';

import { MarkdownLink } from 'shared/ui/MarkdownLink';

import classes from './ReviewNote.module.css';

function NoteLink({ href, children, ...props }: ComponentPropsWithoutRef<'a'> & ExtraProps) {
  let url: URL | null = null;
  try {
    url = href ? new URL(href, window.location.href) : null;
  } catch {
    url = null;
  }
  if (!url || !['http:', 'https:'].includes(url.protocol)) return <span>{children}</span>;
  return (
    <MarkdownLink {...props} href={url.href}>
      {children}
    </MarkdownLink>
  );
}

// An agent wrote the note: it may link Flow's screens and the page, but loads nothing.
const NoteImage = ({ alt }: ComponentPropsWithoutRef<'img'> & ExtraProps) => <span>{alt}</span>;

/** The note a review was opened with, as the Markdown the agent wrote. */
export function ReviewNote({ source }: { source: string }) {
  return (
    <div className={classes.root}>
      <Markdown
        remarkPlugins={[remarkGfm]}
        rehypePlugins={[[rehypeSanitize, defaultSchema]]}
        components={{ a: NoteLink, img: NoteImage }}
      >
        {source}
      </Markdown>
    </div>
  );
}
