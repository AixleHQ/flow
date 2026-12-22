import { modals } from '@mantine/modals';
import { type RefObject, useCallback, useEffect, useRef, useState } from 'react';

import { frameableCanvasUrl } from 'shared/lib/canvasFrame';

import { type CanvasAnchor, type CanvasNote, frameEventFrom } from './canvasMessages';

export interface CanvasDocument {
  path: string;
  name: string;
  kind: 'docx' | 'pdf' | 'sheet' | 'image';
  url: string;
}

export const PAGE_VIEW = 'page';

const openTab = (url: string) => window.open(url, '_blank', 'noopener,noreferrer');

interface Options {
  frameRef: RefObject<HTMLIFrameElement | null>;
  canvasOrigin: string;
  pageUrl: string | null;
  documents: CanvasDocument[];
}

/**
 * The frame's view of a page version: the page itself, or one of its documents in Flow's viewer
 * (docs/design/interactive-pages.md §6.14), and whether the page's annotations are shown. A note
 * made on a document carries its path, and highlighting it opens that document first.
 */
export function useCanvasDocuments({ frameRef, canvasOrigin, pageUrl, documents }: Options) {
  const [shown, setShown] = useState(PAGE_VIEW);
  const [annotations, setAnnotations] = useState(false);
  const [clean, setClean] = useState(false);
  const pendingHighlight = useRef<CanvasAnchor | null>(null);
  const confirmingLink = useRef(false);

  const shownDocument = documents.find((d) => d.path === shown) ?? null;
  const current = shownDocument ? shownDocument.path : PAGE_VIEW;
  const src = shownDocument ? frameableCanvasUrl(shownDocument.url, canvasOrigin) : pageUrl;

  const post = (message: object) => frameRef.current?.contentWindow?.postMessage(message, canvasOrigin);

  const show = (path: string) => {
    if (path === current) return;
    setAnnotations(false);
    setShown(path);
  };
  const showRef = useRef(show);
  const documentsRef = useRef(documents);
  useEffect(() => {
    showRef.current = show;
    documentsRef.current = documents;
  });

  useEffect(() => {
    const onMessage = (event: MessageEvent) => {
      const frame = frameRef.current?.contentWindow;
      if (!frame || event.source !== frame || event.origin !== canvasOrigin) return;
      const frameEvent = frameEventFrom(event.data, window.location.origin);
      if (!frameEvent) return;
      if (frameEvent.kind === 'open') {
        // The page's own script can post this without a click, and an address can carry data out:
        // the person sees where any link outside Flow goes first (interactive-pages.md §6.14).
        if (!frameEvent.external) openTab(frameEvent.url);
        else if (!confirmingLink.current) {
          confirmingLink.current = true;
          modals.openConfirmModal({
            title: 'Open this link?',
            children: `The page links to another site: ${frameEvent.url}`,
            styles: { body: { overflowWrap: 'anywhere' } },
            labels: { confirm: 'Open in a new tab', cancel: 'Cancel' },
            onConfirm: () => openTab(frameEvent.url),
            onClose: () => {
              confirmingLink.current = false;
            },
          });
        }
        return;
      }
      if (frameEvent.kind === 'show') {
        if (documentsRef.current.some((d) => d.path === frameEvent.file)) showRef.current(frameEvent.file);
        return;
      }
      setAnnotations(frameEvent.annotations);
      if (frameEvent.revealed) setClean(false);
    };
    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [frameRef, canvasOrigin]);

  const onLoad = () => {
    post({ type: 'flow:documents', files: documents.map((d) => d.path), open: true });
    if (clean) post({ type: 'flow:view', view: 'clean' });
    if (pendingHighlight.current) {
      post({ type: 'flow:highlight', anchor: pendingHighlight.current });
      pendingHighlight.current = null;
    }
  };

  const showClean = (value: boolean) => {
    setClean(value);
    post({ type: 'flow:view', view: value ? 'clean' : 'annotated' });
  };

  const highlight = (anchor: CanvasAnchor) => {
    const target = anchor.file && documents.some((d) => d.path === anchor.file) ? anchor.file : PAGE_VIEW;
    if (target !== current) {
      pendingHighlight.current = anchor;
      show(target);
      return;
    }
    post({ type: 'flow:highlight', anchor });
  };

  const shownPath = shownDocument?.path ?? null;
  const placeNote = useCallback(
    (note: CanvasNote): CanvasNote =>
      shownPath && note.anchor ? { ...note, anchor: { ...note.anchor, file: shownPath } } : note,
    [shownPath],
  );

  return {
    current,
    shownDocument,
    src,
    annotations: annotations && !shownDocument,
    clean,
    showClean,
    show,
    highlight,
    placeNote,
    onLoad,
  };
}
