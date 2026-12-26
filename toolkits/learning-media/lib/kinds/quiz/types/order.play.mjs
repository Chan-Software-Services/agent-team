// The Playwright driver of the quiz type `order`: answers a shown question right or wrong.
// It moves the items with their Up buttons, by Space when `keys` is true, else by a click: the
// right order is the given one, the wrong one the given one with its first two items swapped.
async function press(area, item, way, keys) {
  const button = area.locator(`[data-item="${item}"] [data-move="${way}"]`);
  if (keys) {
    await button.focus();
    await area.page().keyboard.press(" ");
  } else await button.click();
}

const shownOrder = (area) => area.locator("[data-item]").evaluateAll((rows) => rows.map((row) => Number(row.dataset.item)));

export async function answer({ area, question, right, keys }) {
  const target = question.items.map((item, index) => index);
  if (!right) [target[0], target[1]] = [target[1], target[0]];
  let moves = 0;
  for (const [position, item] of target.entries()) {
    while ((await shownOrder(area)).indexOf(item) > position) {
      await press(area, item, "up", keys);
      moves += 1;
    }
  }
  // Shown already as wanted: a move down and back, since Check waits for a move.
  if (moves === 0) {
    await press(area, target[0], "down", keys);
    await press(area, target[0], "up", keys);
  }
}
