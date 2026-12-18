import { Button, Group, Skeleton, Stack, Text } from '@mantine/core';

import styles from './ColumnMap.module.css';
import { arcText, type MapArc } from './mapModel';
import type { MoveFilter, MovesState } from './types';

interface MovesListProps {
  moves: MovesState;
  arcs: MapArc[];
  filter: MoveFilter;
  days: number;
  columnNames: Map<number, string>;
  onRetry: () => void;
}

const FILTERED_EMPTY: Record<MoveFilter, string> = {
  all: 'moves',
  workflows: 'workflow moves',
  people: 'moves by people',
};

export function MovesList({ moves, arcs, filter, days, columnNames, onRetry }: MovesListProps) {
  return (
    <section className={styles.moves} aria-label="Moves">
      <Text component="h2" size="sm" fw={600}>
        Moves
      </Text>
      {moves.status === 'loading' && (
        <Stack gap={6} mt={8} aria-busy="true">
          <Skeleton height={14} width="40%" />
          <Skeleton height={14} width="32%" />
        </Stack>
      )}
      {moves.status === 'error' && (
        <Group gap={10} mt={8} role="alert">
          <Text size="sm" c="var(--app-text-secondary)">
            Couldn&apos;t load moves.
          </Text>
          <Button size="compact-xs" variant="default" onClick={onRetry}>
            Try again
          </Button>
        </Group>
      )}
      {moves.status === 'ready' &&
        (arcs.length > 0 ? (
          <ul className={styles.movesList}>
            {arcs.map((arc) => (
              <li key={arc.key} className={styles.movesItem} data-planned={arc.planned || undefined}>
                {columnNames.get(arc.fromId)} → {columnNames.get(arc.toId)}{' '}
                <span className={styles.movesMeta}>
                  · {arcText(arc)}
                  {arc.planned && ' · planned'}
                </span>
              </li>
            ))}
          </ul>
        ) : (
          <Text size="sm" mt={8} c="var(--app-text-secondary)">
            No {FILTERED_EMPTY[filter]} in the last {days} days.
          </Text>
        ))}
    </section>
  );
}
