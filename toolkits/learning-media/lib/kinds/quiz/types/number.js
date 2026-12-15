// The quiz type `number`: a text box for a number, `answer` a number, `tolerance` how far off is
// still right (0 when there is none), and an optional `unit` shown beside the box. The typed text
// is read without spaces and commas, with "." as the decimal point and an optional leading "-".
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
(function () {
  var style =
    ".number-row { display: flex; align-items: center; gap: 0.6rem; margin: 0 0 1.25rem; }\n" +
    ".number-input { flex: 0 1 16rem; min-width: 0; padding: 0.65rem 0.8rem; border: 1px solid var(--line);" +
    " border-radius: var(--radius); background: var(--surface); color: var(--text); font: inherit; }\n" +
    ".number-input:disabled { opacity: 1; color: var(--text); }\n" +
    ".number-input.right { border-color: var(--right); background: var(--right-bg); }\n" +
    ".number-input.wrong { border-color: var(--wrong); background: var(--wrong-bg); }\n" +
    ".number-row .unit { color: var(--muted); }\n";

  // The typed text's number, or null when it is not one.
  function parsed(text) {
    if (typeof text !== "string") return null;
    var bare = text.replace(/[\s,]/g, "");
    return /^-?(\d+(\.\d*)?|\.\d+)$/.test(bare) ? Number(bare) : null;
  }

  // The number with a comma between each three digits of its whole part.
  function grouped(value) {
    var parts = String(Math.abs(value)).split(".");
    var whole = parts[0].replace(/\B(?=(\d{3})+$)/g, ",");
    return (value < 0 ? "-" : "") + whole + (parts.length > 1 ? "." + parts[1] : "");
  }

  function tolerance(q) {
    return q.tolerance === undefined ? 0 : q.tolerance;
  }

  // A decimal as written, "-1.25", "142984" or a number's own "1e-7", as { digits, scale }: the
  // value is the BigInt digits over 10 to the scale, so a sum of two decimals is exact.
  function decimal(text) {
    var parts = /^(-?)(\d*)(?:\.(\d*))?(?:e([+-]?\d+))?$/.exec(text);
    var fraction = parts[3] || "";
    var scale = fraction.length - Number(parts[4] || 0);
    var digits = BigInt(parts[1] + ((parts[2] + fraction) || "0"));
    return scale < 0 ? { digits: digits * BigInt(10) ** BigInt(-scale), scale: 0 } : { digits: digits, scale: scale };
  }

  // The decimal's digits at a finer scale.
  function at(value, scale) {
    return value.digits * BigInt(10) ** BigInt(scale - value.scale);
  }

  // Whether the typed text is within the tolerance of the answer, each read as the decimal it is
  // written as, so 1 is right for 1.1 within 0.1 though 1.1 - 1 is more than 0.1 in binary.
  function within(text, q) {
    var value = decimal(text);
    var answer = decimal(String(q.answer));
    var margin = decimal(String(tolerance(q)));
    var scale = Math.max(value.scale, answer.scale, margin.scale);
    var off = at(value, scale) - at(answer, scale);
    return (off < BigInt(0) ? -off : off) <= at(margin, scale);
  }

  registerQuizType({
    type: "number",
    label: "Type a number",
    validate: function (q) {
      var problems = [];
      if (typeof q.answer !== "number" || !isFinite(q.answer)) problems.push("answer must be a number");
      if (q.tolerance !== undefined && (typeof q.tolerance !== "number" || !isFinite(q.tolerance) || q.tolerance < 0)) problems.push("tolerance, when there is one, must be a number of 0 or more");
      if (q.unit !== undefined && (typeof q.unit !== "string" || q.unit.trim() === "")) problems.push("unit, when there is one, must be non-empty text");
      return problems;
    },
    render: function (q, element) {
      if (!document.getElementById("quiz-type-style-number")) {
        var sheet = make("style", "", style);
        sheet.id = "quiz-type-style-number";
        document.head.appendChild(sheet);
      }
      var row = make("div", "number-row");
      var input = make("input", "number-input");
      input.type = "text";
      input.autocomplete = "off";
      input.spellcheck = false;
      input.setAttribute("aria-label", q.unit ? "Your answer, in " + q.unit : "Your answer");
      row.appendChild(input);
      if (q.unit) {
        var unit = make("span", "unit", q.unit);
        unit.setAttribute("aria-hidden", "true");
        row.appendChild(unit);
      }
      element.appendChild(row);
      input.focus({ preventScroll: true });
      return {
        read: function () { return parsed(input.value) === null ? null : input.value; },
        reveal: function (result) { input.classList.add(result.correct ? "right" : "wrong"); },
      };
    },
    check: function (q, answer) {
      var shown = grouped(q.answer) + (q.unit ? " " + q.unit : "") + (tolerance(q) > 0 ? " (± " + grouped(tolerance(q)) + ")" : "");
      return { correct: parsed(answer) !== null && within(answer.replace(/[\s,]/g, ""), q), shown: shown };
    },
  });
})();
