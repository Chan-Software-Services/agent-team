// The Playwright driver of the quiz type `multiple`: answers a shown question right or wrong.
import { pickOptions } from "../drive.mjs";

// A wrong pick: the right ones with option 0 added, or with it taken away (option 1 alone when 0
// was the only right one).
function wrongPick(answer) {
  if (!answer.includes(0)) return [...answer, 0];
  const rest = answer.filter((index) => index !== 0);
  return rest.length > 0 ? rest : [1];
}

export async function answer({ area, question, right, keys }) {
  await pickOptions(area, right ? question.answer : wrongPick(question.answer), keys);
}
