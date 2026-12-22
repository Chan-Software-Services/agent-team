// What the types' Playwright drivers share: picking options among the engine's choice buttons.
//
//   pickOptions(area, indexes, keys)   picks each option index in `area` (a Locator of the
//                                      question's answer controls), by its number key when `keys`
//                                      is true, else by a click
export async function pickOptions(area, indexes, keys) {
  for (const index of indexes) {
    const button = area.locator(`[data-option="${index}"]`);
    if (keys) await area.page().keyboard.press(await button.getAttribute("data-pick"));
    else await button.click();
  }
}
