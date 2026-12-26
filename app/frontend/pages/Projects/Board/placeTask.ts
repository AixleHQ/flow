/** The task fields a move reads and writes. */
export interface PlacedTask {
  id: number;
  boardColumnId: number;
  position: number;
}

export interface Place {
  boardColumnId: number;
  position: number;
  /** The end of the column: the server picks the slot, past cards not loaded here, and shifts nothing. */
  append?: boolean;
}

/**
 * `tasks` with one task moved from `from` to `to`, the others shifted as TaskService#place shifts
 * them: into another column, the cards at the target slot and below it move down one; within a
 * column, the cards between the old slot and the new one close up. Positions stay in the server's
 * numbering, gaps included, so the board shows the order the server will hold.
 */
export function placeTask<T extends PlacedTask>(tasks: T[], taskId: number, from: Place, to: Place): T[] {
  if (!tasks.some((task) => task.id === taskId)) return tasks;
  const sameColumn = from.boardColumnId === to.boardColumnId;

  const shift = (task: T): number => {
    if (to.append) return 0;
    if (task.boardColumnId !== to.boardColumnId) return 0;
    if (!sameColumn) return task.position >= to.position ? 1 : 0;
    if (from.position < to.position) return task.position > from.position && task.position <= to.position ? -1 : 0;
    return task.position >= to.position && task.position < from.position ? 1 : 0;
  };

  return tasks.map((task) => {
    if (task.id === taskId) return { ...task, boardColumnId: to.boardColumnId, position: to.position };
    const by = shift(task);
    return by === 0 ? task : { ...task, position: task.position + by };
  });
}
