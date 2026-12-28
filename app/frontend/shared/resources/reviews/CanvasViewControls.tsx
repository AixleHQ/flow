import { Select, Switch } from '@mantine/core';
import { IconFiles } from '@tabler/icons-react';

import { plural } from './reviewNotes';
import { type CanvasDocument, PAGE_VIEW } from './useCanvasDocuments';

interface Props {
  documents: CanvasDocument[];
  current: string;
  onShow: (path: string) => void;
  annotations: boolean;
  clean: boolean;
  onClean: (clean: boolean) => void;
  /** Notes waiting on each view, by document path or PAGE_VIEW. */
  noteCounts?: Record<string, number>;
}

export function CanvasViewControls({ documents, current, onShow, annotations, clean, onClean, noteCounts }: Props) {
  const label = (view: string, name: string) => {
    const count = noteCounts?.[view] ?? 0;
    return count > 0 ? `${name} · ${plural(count, 'note')}` : name;
  };
  const data = [
    { value: PAGE_VIEW, label: label(PAGE_VIEW, 'Page') },
    ...documents.map((d) => ({ value: d.path, label: label(d.path, d.name) })),
  ];

  return (
    <>
      {documents.length > 0 && (
        <Select
          aria-label="Show"
          size="xs"
          w={280}
          leftSection={<IconFiles size={14} />}
          data={data}
          value={current}
          onChange={(value) => value && onShow(value)}
          allowDeselect={false}
          searchable
          // A click on already selected text makes the browser drop the selection after onClick,
          // so typing would join the shown name. Collapsing it first keeps the select() below.
          onMouseDown={(event) => event.button === 0 && event.currentTarget.setSelectionRange(0, 0)}
          onClick={(event) => event.currentTarget.select()}
          nothingFoundMessage="No documents match"
          comboboxProps={{ withinPortal: true }}
        />
      )}
      {annotations && (
        <Switch
          size="xs"
          label="Annotations"
          checked={!clean}
          onChange={(event) => onClean(!event.currentTarget.checked)}
        />
      )}
    </>
  );
}
