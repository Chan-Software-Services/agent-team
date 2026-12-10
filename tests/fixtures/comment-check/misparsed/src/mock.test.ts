import { vi } from "vitest";

vi.mock("x", async (importOriginal) => {
  const actual = await importOriginal<typeof import('x')>(); // Keep the rest real.
  // Replace only the clock.
  return { ...actual, now: () => 0 };
});
