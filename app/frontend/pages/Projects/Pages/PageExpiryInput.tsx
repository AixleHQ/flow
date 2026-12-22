import { Stack, Switch } from '@mantine/core';
import { DatePickerInput, type DatePickerPreset } from '@mantine/dates';
import dayjs from 'dayjs';

import { dayAfter } from './pageExpiry';

const PRESETS: [number, string][] = [
  [7, 'In a week'],
  [30, 'In 30 days'],
  [90, 'In 90 days'],
  [365, 'In a year'],
];

/** The last day a page is served, `YYYY-MM-DD` in the browser's time zone, or null for a page that never expires. */
export function PageExpiryInput({
  value,
  onChange,
  defaultDays,
}: {
  value: string | null;
  onChange: (day: string | null) => void;
  defaultDays: number;
}) {
  const presets: DatePickerPreset<'default'>[] = PRESETS.map(([days, label]) => ({ value: dayAfter(days), label }));

  return (
    <Stack gap="xs">
      {value !== null && (
        <DatePickerInput
          label="Expires on"
          description="The page is served to the end of this day."
          value={value}
          onChange={(day) => day && onChange(day)}
          presets={presets}
          minDate={dayjs().format('YYYY-MM-DD')}
          valueFormat="MMM D, YYYY"
        />
      )}
      <Switch
        label="Never expires"
        checked={value === null}
        onChange={(event) => onChange(event.currentTarget.checked ? null : dayAfter(defaultDays))}
      />
    </Stack>
  );
}
