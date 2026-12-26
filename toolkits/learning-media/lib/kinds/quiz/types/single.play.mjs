// The Playwright driver of the quiz type `single`: answers a shown question right or wrong.
import { pickOptions } from "../drive.mjs";

export async function answer({ area, question, right, keys }) {
  const index = right ? question.answer : (question.answer + 1) % question.options.length;
  await pickOptions(area, [index], keys);
}
