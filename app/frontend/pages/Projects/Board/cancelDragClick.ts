// The click a drag ends with can land on the dragged card itself when the drop beats the drag
// overlay's first paint. dnd-kit stops that click from propagating but does not cancel it, so the
// card's own handler never runs and the browser follows the card's link with a full page load.

function cancelClick(event: MouseEvent) {
  // A click made with the keyboard (Enter on a focused card) has no detail and ends no drag.
  if (event.detail > 0) event.preventDefault();
}

function stopCancelling() {
  window.removeEventListener('click', cancelClick, true);
}

/** Call when a pointer drag starts. Holds until the next press, which is where an ordinary click begins. */
export function cancelDragClick() {
  window.addEventListener('click', cancelClick, true);
  window.addEventListener('pointerdown', stopCancelling, { capture: true, once: true });
}
