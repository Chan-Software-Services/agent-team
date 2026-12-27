// The Playwright driver of the quiz type `truefalse`: answers a shown question right or wrong.
import { pickOptions } from "../drive.mjs";

export async function answer({ area, question, right, keys }) {
  const value = right ? question.answer : !question.answer;
  await pickOptions(area, [value ? 0 : 1], keys);
}
