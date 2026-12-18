export type PageAccess = 'read' | 'edit';

/** The two id lists the server keeps: `page_ids` and `edit_page_ids`. */
export interface PageAccessValue {
  readIds: number[];
  editIds: number[];
}

/** Edit wins for a page on both lists, as it does on the server. */
export const accessOf = (value: PageAccessValue, id: number): PageAccess | null => {
  if (value.editIds.includes(id)) return 'edit';
  if (value.readIds.includes(id)) return 'read';
  return null;
};

/** Puts a page on one list only, or takes it off both with `null`. */
export const withAccess = (value: PageAccessValue, id: number, access: PageAccess | null): PageAccessValue => {
  const readIds = value.readIds.filter((pageId) => pageId !== id);
  const editIds = value.editIds.filter((pageId) => pageId !== id);
  if (access === 'read') readIds.push(id);
  if (access === 'edit') editIds.push(id);
  return { readIds, editIds };
};
