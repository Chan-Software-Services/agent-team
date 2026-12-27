// The Playwright driver of the quiz type `match`: answers a shown question right or wrong.
// It chooses each left item's right item, by the arrow keys in the focused select when `keys` is
// true, else by the pointer; the wrong answer swaps the first two pairs' right items.
export async function answer({ area, question, right, keys }) {
  const target = question.pairs.map((pair, index) => index);
  if (!right) [target[0], target[1]] = [target[1], target[0]];
  const selects = area.locator("select");
  for (const [index, value] of target.entries()) {
    const select = selects.nth(index);
    if (keys) {
      await select.focus();
      const values = await select.locator("option").evaluateAll((options) => options.map((option) => option.value));
      const steps = values.indexOf(String(value)) - values.indexOf(await select.inputValue());
      for (let step = 0; step < Math.abs(steps); step += 1) await area.page().keyboard.press(steps > 0 ? "ArrowDown" : "ArrowUp");
    } else await select.selectOption(String(value));
  }
}
