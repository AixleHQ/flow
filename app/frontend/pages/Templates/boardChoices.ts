// The board key and name rules of Boards::Key and Boards::Compose, in their words: the
// server refuses the same names and keys with the same texts at install.

const KEY_FORMAT = /^[A-Z0-9]{2,5}$/;
const RESERVED_KEYS = ['MAP'];

export interface BoardRef {
  key: string;
  name: string;
}

/** What a key field accepts as it is typed: upper-case letters and digits, five at most. */
export const keyInput = (value: string) =>
  value
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '')
    .slice(0, 5);

/** The key a name gives: its first three letters or digits, with a digit 2–9 while taken. */
export function deriveKey(name: string, taken: string[]): string {
  const base = (name.toUpperCase().match(/[A-Z0-9]/g) ?? []).slice(0, 3).join('');
  if (base.length < 2) return '';

  const unavailable = new Set([...taken, ...RESERVED_KEYS]);
  if (!unavailable.has(base)) return base;
  for (let digit = 2; digit <= 9; digit += 1) {
    const candidate = base.length < 5 ? `${base}${digit}` : `${base.slice(0, 4)}${digit}`;
    if (!unavailable.has(candidate)) return candidate;
  }
  return '';
}

export function boardNameError(name: string, others: BoardRef[]): string | null {
  const wanted = name.trim().toLowerCase();
  if (!wanted) return 'Name is required.';
  const taken = others.find((board) => board.name.trim().toLowerCase() === wanted);
  return taken ? `${taken.name} already exists. Pick another name.` : null;
}

export function boardKeyError(key: string, others: BoardRef[]): string | null {
  if (!KEY_FORMAT.test(key)) return 'Use 2–5 letters or digits.';
  if (RESERVED_KEYS.includes(key)) return `${key} is reserved.`;
  const holder = others.find((board) => board.key === key);
  return holder ? `${key} is already used by ${holder.name}.` : null;
}

/** "A", "A and B", "A, B and C". */
export const andJoin = (names: string[]) =>
  names.length < 2 ? names.join('') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`;

/** A board of the template as the install plan describes it; `columns` are column keys. */
export interface TemplateBoard extends BoardRef {
  columns: string[];
  errors: string[];
}

export interface PlanColumn {
  key: string;
  name: string;
  action: 'create' | 'reuse';
  existingId?: number;
}

/** A reused column that already runs a workflow other than the template's. */
export interface WorkflowConflict {
  column: string;
  columnName: string;
  projectWorkflow: { id: number; name: string };
  templateWorkflow: string;
}

/** What the person chose for one template board; `target` is a project board key. */
export interface BoardDraft {
  action: 'new' | 'merge' | null;
  target: string | null;
  name: string;
  key: string;
  keyTouched: boolean;
}

export interface SelectedBoard {
  board: string;
  action?: string;
  targetBoard?: string;
  name?: string;
  key?: string;
}

export const defaultDraft = (board: TemplateBoard): BoardDraft => ({
  action: null,
  target: null,
  name: board.name,
  key: board.key,
  keyTouched: false,
});

/** The drafts a page opens with: the choices it was sent back with, else none. */
export function initialDrafts(boards: TemplateBoard[], selected: SelectedBoard[]): Record<string, BoardDraft> {
  return Object.fromEntries(
    boards.map((board) => {
      const chosen = selected.find((s) => s.board.toUpperCase() === board.key);
      const action = chosen?.action === 'new' || chosen?.action === 'merge' ? chosen.action : null;
      return [
        board.key,
        {
          action,
          target: chosen?.targetBoard ? chosen.targetBoard.toUpperCase() : null,
          name: chosen?.name || board.name,
          key: chosen?.key ? keyInput(chosen.key) : board.key,
          keyTouched: Boolean(chosen?.key),
        },
      ];
    }),
  );
}

/** Why each new board's name or key cannot be used, beside the project's boards and the new boards before it. */
export function draftErrors(drafts: BoardDraft[], projectBoards: BoardRef[]) {
  const claimed: BoardRef[] = [];
  return drafts.map((draft) => {
    if (draft.action !== 'new') return { name: null, key: null };
    const others = [...projectBoards, ...claimed];
    claimed.push({ name: draft.name.trim(), key: draft.key });
    return { name: boardNameError(draft.name, others), key: boardKeyError(draft.key, others) };
  });
}

export const draftOpen = (draft: BoardDraft) => draft.action === null || (draft.action === 'merge' && !draft.target);

/** The install request's `boards`: template board key → the choice. */
export function boardsPayload(boards: TemplateBoard[], drafts: BoardDraft[]) {
  return Object.fromEntries(
    boards.map((board, index) => {
      const draft = drafts[index];
      return [
        board.key,
        draft.action === 'new'
          ? { action: 'new', name: draft.name.trim(), key: draft.key }
          : { action: draft.action, target_board: draft.target },
      ];
    }),
  );
}
