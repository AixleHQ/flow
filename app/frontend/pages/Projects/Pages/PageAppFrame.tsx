import { IconApps } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import type { Page } from '@/types/generated';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { appCompanyProjectPagePath } from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';

import classes from './PageScreen.module.css';

interface Props {
  projectId: number;
  page: Page;
  active: boolean;
  reload: number;
}

function asleepText(page: Page) {
  if (page.chatStatus === 'paused' || !page.live) return 'This page is paused.';
  if (page.chatStatus === 'suspended' || page.chatStatus === 'none') return 'The session behind this app is asleep.';
  return 'The app is starting…';
}

/** The App tab (docs/design/interactive-pages.md §6.5): the page agent's server, through `pages`. */
export function PageAppFrame({ projectId, page, active, reload }: Props) {
  const available = page.live && page.appAvailable;
  const key = `${page.currentSessionId}:${page.appGeneration}:${reload}`;
  const [entry, setEntry] = useState<{ key: string; url: string } | null>(null);
  const frameRef = useRef<HTMLIFrameElement>(null);

  useEffect(() => {
    if (!available) return;
    let cancelled = false;
    apiRequest<{ url: string }>(appCompanyProjectPagePath(projectId, page.id), { method: 'POST' }).then(
      ({ url }) => {
        if (!cancelled) setEntry({ key, url });
      },
      (error: unknown) => {
        if (!cancelled) notifyApiFailure(error, 'The app could not be opened.');
      },
    );
    return () => {
      cancelled = true;
    };
  }, [available, key, projectId, page.id]);

  const src = available && entry?.key === key ? entry.url : null;

  useEffect(() => {
    if (active && src) frameRef.current?.focus();
  }, [active, src]);

  if (!src) {
    return active ? (
      <div className={classes.empty}>
        <EmptyState icon={<IconApps size={22} />} title={available ? 'Opening the app…' : asleepText(page)} />
      </div>
    ) : null;
  }

  return (
    <iframe
      ref={frameRef}
      src={src}
      hidden={!active}
      title={`${page.title} — app`}
      sandbox="allow-scripts allow-same-origin allow-forms allow-popups allow-modals allow-downloads"
      referrerPolicy="no-referrer"
      className={classes.frame}
      onLoad={() => active && frameRef.current?.focus()}
    />
  );
}
