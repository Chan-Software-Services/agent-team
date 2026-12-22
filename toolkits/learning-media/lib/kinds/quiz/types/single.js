// The quiz type `single`: one right option of 2 to 8, `answer` its index.
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
registerQuizType({
  type: "single",
  label: "Pick one",
  validate: function (q) {
    var problems = [];
    var options = q.options;
    if (!Array.isArray(options) || options.length < 2 || options.length > 8) problems.push("options must be a list of 2 to 8");
    else if (!options.every(function (option) { return typeof option === "string" && option.trim() !== ""; })) problems.push("each option must be non-empty text");
    if (!Number.isInteger(q.answer)) problems.push("answer must be an option's index");
    else if (Array.isArray(options) && (q.answer < 0 || q.answer >= options.length)) problems.push("answer " + q.answer + " is out of range, options run 0 to " + (options.length - 1));
    return problems;
  },
  render: function (q, element, shuffle) {
    var controls = choiceControls(element, q.options, { shuffle: shuffle });
    return {
      read: function () {
        var picked = controls.read();
        return picked.length === 1 ? picked[0] : null;
      },
      reveal: function () { controls.reveal([q.answer]); },
    };
  },
  check: function (q, answer) {
    return { correct: answer === q.answer, shown: q.options[q.answer] };
  },
});
