import { COLUMN_GROUPS, type ColumnGroup } from './columns';
import classes from './Dashboard.module.css';
import { FilterMenu } from './FilterBar';
import type { SortKey } from './urlState';

interface PickerColumn {
  key: SortKey;
  label: string;
  group: ColumnGroup;
}

interface Props {
  columns: PickerColumn[];
  hidden: SortKey[];
  onChange: (hidden: SortKey[]) => void;
}

export default function ColumnPicker({ columns, hidden, onChange }: Props) {
  const hiddenCount = columns.filter((column) => hidden.includes(column.key)).length;
  const groups = COLUMN_GROUPS.map((group) => ({
    group,
    columns: columns.filter((column) => column.group === group),
  })).filter((entry) => entry.columns.length > 0);

  const toggle = (key: SortKey) =>
    onChange(hidden.includes(key) ? hidden.filter((item) => item !== key) : [...hidden, key]);

  return (
    <FilterMenu label="Columns" summary={hiddenCount > 0 ? `${hiddenCount} hidden` : null} align="end">
      <div className={classes.columnGroups}>
        {groups.map((entry) => (
          <fieldset key={entry.group} className={classes.filterGroup}>
            <legend className={classes.columnGroupLegend}>{entry.group}</legend>
            {entry.columns.map((column) => (
              <label key={column.key} className={classes.choice}>
                <input type="checkbox" checked={!hidden.includes(column.key)} onChange={() => toggle(column.key)} />
                {column.label}
              </label>
            ))}
          </fieldset>
        ))}
      </div>
      <button type="button" className={classes.showAll} disabled={hiddenCount === 0} onClick={() => onChange([])}>
        Show all
      </button>
    </FilterMenu>
  );
}
