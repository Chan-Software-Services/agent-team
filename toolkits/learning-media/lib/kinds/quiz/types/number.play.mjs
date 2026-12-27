// The Playwright driver of the quiz type `number`: answers a shown question right or wrong.
// The right answer is typed with thousands commas, the wrong one just past the tolerance.
const grouped = (value) => value.toLocaleString("en-US", { maximumFractionDigits: 20 });

export async function answer({ page, area, question, right, keys }) {
  const box = area.locator("input");
  if (keys) await box.focus();
  else await box.click();
  await page.keyboard.type(right ? grouped(question.answer) : String(question.answer + (question.tolerance ?? 0) + 1));
}
