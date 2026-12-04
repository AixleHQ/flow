export const PRIORITY_OPTIONS = [
  { value: 'high', label: 'High' },
  { value: 'normal', label: 'Normal' },
  { value: 'low', label: 'Low' },
];

export const priorityLabel = (value: string) =>
  PRIORITY_OPTIONS.find((option) => option.value === value)?.label ?? value;
