import { Head, usePage } from '@inertiajs/react';
import { Box, Text } from '@mantine/core';
import { useState } from 'react';

import type BoardColumn from 'types/generated/BoardColumn';
import type Project from 'types/generated/Project';

import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { PageHeader } from 'shared/ui/PageHeader';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { ColumnMap } from './ColumnMap/ColumnMap';
import { MapControls } from './ColumnMap/MapControls';
import type { MapBoard, MoveFilter } from './ColumnMap/types';
import { useMoves } from './ColumnMap/useMoves';

interface Props {
  project: Project;
  columns: BoardColumn[];
  boards: MapBoard[];
  recentBoardKeys: string[];
  movesWindows: number[];
  movesWindow: number;
  cableStream?: string;
  [key: string]: unknown;
}

const ColumnMapPage = () => {
  const { project, columns, boards, recentBoardKeys, movesWindows, movesWindow, cableStream } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();

  const [days, setDays] = useState(movesWindow);
  const [filter, setFilter] = useState<MoveFilter>('all');
  const [fullNodes, setFullNodes] = useState(false);
  const [showList, setShowList] = useState(false);
  const { moves, retry } = useMoves(project.id, days);

  useInertiaCableStream(cableStream, { only: ['columns', 'boards'], debounceMs: 1000, maxWaitMs: 3000 });

  return (
    <>
      <Head title={`Column map — ${project.name}`} />
      <Box>
        <PageHeader
          title="Column map"
          subtitle="Where tasks are and how they move. Read-only: open a board to move tasks."
          mb={boards.length === 1 ? 4 : 16}
        />
        {boards.length === 1 && (
          <Text size="sm" c="var(--app-text-tertiary)" mb={16}>
            Add a board to split this process. Columns can sit on several boards.
          </Text>
        )}
        <MapControls
          windows={movesWindows}
          days={days}
          onDaysChange={setDays}
          filter={filter}
          onFilterChange={setFilter}
          fullNodes={fullNodes}
          onFullNodesChange={setFullNodes}
          showList={showList}
          onShowListChange={setShowList}
        />
        <ColumnMap
          projectId={project.id}
          columns={columns}
          boards={boards}
          recentBoardKeys={recentBoardKeys}
          canExecute={canExecute}
          fullNodes={fullNodes}
          showList={showList}
          filter={filter}
          days={days}
          moves={moves}
          onRetryMoves={retry}
        />
      </Box>
    </>
  );
};

setPageLayout(ColumnMapPage, persistentProjectLayout);

export default ColumnMapPage;
