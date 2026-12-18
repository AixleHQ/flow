import { NativeSelect, SegmentedControl, Switch } from '@mantine/core';

import styles from './ColumnMap.module.css';
import type { MoveFilter } from './types';

const FILTERS: Array<{ value: MoveFilter; label: string }> = [
  { value: 'all', label: 'All moves' },
  { value: 'workflows', label: 'Workflows' },
  { value: 'people', label: 'People' },
];

interface MapControlsProps {
  windows: number[];
  days: number;
  onDaysChange: (days: number) => void;
  filter: MoveFilter;
  onFilterChange: (filter: MoveFilter) => void;
  fullNodes: boolean;
  onFullNodesChange: (on: boolean) => void;
  showList: boolean;
  onShowListChange: (on: boolean) => void;
}

export function MapControls({
  windows,
  days,
  onDaysChange,
  filter,
  onFilterChange,
  fullNodes,
  onFullNodesChange,
  showList,
  onShowListChange,
}: MapControlsProps) {
  return (
    <div className={styles.controls}>
      <NativeSelect
        size="xs"
        aria-label="Time window"
        data={windows.map((window) => ({ value: String(window), label: `Last ${window} days` }))}
        value={String(days)}
        onChange={(event) => onDaysChange(Number(event.currentTarget.value))}
      />
      <SegmentedControl
        size="xs"
        aria-label="Moves by"
        data={FILTERS}
        value={filter}
        onChange={(value) => onFilterChange(value as MoveFilter)}
      />
      <Switch
        size="xs"
        label="Full nodes"
        checked={fullNodes}
        onChange={(event) => onFullNodesChange(event.currentTarget.checked)}
      />
      <Switch
        size="xs"
        label="Show as list"
        checked={showList}
        onChange={(event) => onShowListChange(event.currentTarget.checked)}
      />
      <span className={styles.legend}>
        <span className={styles.legendItem}>
          <svg width="26" height="6" aria-hidden="true">
            <path d="M0 3h26" className={styles.legendObserved} />
          </svg>
          Observed moves
        </span>
        <span className={styles.legendItem}>
          <svg width="26" height="6" aria-hidden="true">
            <path d="M0 3h26" className={styles.legendPlanned} />
          </svg>
          Planned: open gates
        </span>
      </span>
    </div>
  );
}
