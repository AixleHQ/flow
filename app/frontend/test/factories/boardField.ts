import type BoardField from '@/types/generated/BoardField';

export const buildBoardField = (overrides: Partial<BoardField> = {}): BoardField => ({
  id: 300,
  key: 'start_date',
  label: 'Start date',
  fieldType: 'date',
  options: [],
  description: null,
  position: 1,
  ...overrides,
});
