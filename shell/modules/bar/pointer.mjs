// Hit tests against the pointer the bar's popout feeds its contents, as hover handlers inside the popout see no pointer (docs/design.md 2.10).

// Whether the window point `pointer` (x below 0 when off the window) lies on `item`. `_shifts` counts the layout's moves under a still pointer; passing it from a binding makes the binding run again on them.
export function under(item, pointer, _shifts) {
  if (pointer.x < 0) return false;
  const at = item.mapFromItem(null, pointer.x, pointer.y);
  return at.x >= 0 && at.y >= 0 && at.x < item.width && at.y < item.height;
}
