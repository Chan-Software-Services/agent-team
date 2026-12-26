// A try's delay line: how long from a press to the first picture drawn that has it.
//
//   const delay = delayLine(line, report);   `report({ presses, median?, slowest? })` is told the
//                                            figures whenever they change
//   delay.start()                            a new connection to a try: nothing measured yet
//   delay.pressed(n)                         input number n was a press
//   delay.drawn(input)                       a picture that has every input up to `input` is drawn
const counted = 50;

export function delayLine(line, report) {
  // The presses no picture has shown yet, and how long each of the last ones took.
  let waiting = [];
  let took = [];
  let presses = 0;
  let on = false;

  function say() {
    const sorted = [...took].sort((a, b) => a - b);
    const half = sorted.length >> 1;
    const median = Math.round(sorted.length % 2 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2);
    const slowest = Math.round(sorted.at(-1));
    line.textContent = presses ? `Delay: ${median} ms, slowest ${slowest} ms` : "Delay: press the page to measure";
    report(presses ? { presses, median, slowest } : { presses });
  }

  return {
    start() {
      waiting = [];
      took = [];
      presses = 0;
      on = true;
      line.hidden = false;
      say();
    },
    pressed(n) {
      if (on) waiting.push({ n, at: performance.now() });
    },
    drawn(input) {
      const shown = waiting.filter(({ n }) => n <= input);
      if (!shown.length) return;
      waiting = waiting.filter(({ n }) => n > input);
      presses += shown.length;
      took = [...took, ...shown.map(({ at }) => performance.now() - at)].slice(-counted);
      say();
    },
  };
}
