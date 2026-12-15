// The Playwright driver of the quiz type `typed`: answers a shown question right or wrong.
// The right answer is the first accepted one as a careless typist gives it: spaces around and
// doubled, decomposed accents and, unless the question is case-sensitive, the case swapped of each
// letter whose other case is as long, since ß's upper case SS is another answer.
function otherCase(c) {
  const other = c === c.toUpperCase() ? c.toLowerCase() : c.toUpperCase();
  return other.length === c.length ? other : c;
}

function carelessly(text, caseSensitive) {
  const swapped = caseSensitive ? text : [...text].map(otherCase).join("");
  return `  ${swapped.replace(/ /g, "  ").normalize("NFD")} `;
}

export async function answer({ page, area, question, right, keys }) {
  const box = area.locator("input");
  if (keys) await box.focus();
  else await box.click();
  await page.keyboard.type(right ? carelessly(question.answer[0], question.case_sensitive === true) : `not ${question.answer[0]}`);
}
