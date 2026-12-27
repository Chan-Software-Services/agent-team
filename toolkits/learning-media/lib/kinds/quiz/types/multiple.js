// The quiz type `multiple`: options 2 to 8, `answer` the list of the right ones' indexes, at least
// one; right only when exactly those are chosen.
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
registerQuizType({
  type: "multiple",
  label: "Pick all that apply",
  validate: function (q) {
    var problems = [];
    var options = q.options;
    var sized = Array.isArray(options) && options.length >= 2 && options.length <= 8;
    if (!sized) problems.push("options must be a list of 2 to 8");
    else if (!options.every(function (option) { return typeof option === "string" && option.trim() !== ""; })) problems.push("each option must be non-empty text");
    if (!Array.isArray(q.answer) || q.answer.length === 0) problems.push("answer must be a list of at least one option index");
    else if (!q.answer.every(function (index) { return Number.isInteger(index); })) problems.push("answer must hold only option indexes");
    else {
      var seen = {};
      q.answer.forEach(function (index) {
        if (sized && (index < 0 || index >= options.length)) problems.push("answer " + index + " is out of range, options run 0 to " + (options.length - 1));
        if (seen[index]) problems.push("answer " + index + " is listed twice");
        seen[index] = true;
      });
    }
    return problems;
  },
  render: function (q, element, shuffle) {
    var controls = choiceControls(element, q.options, { shuffle: shuffle, multiple: true });
    return {
      read: function () {
        var picked = controls.read();
        return picked.length > 0 ? picked : null;
      },
      reveal: function () { controls.reveal(q.answer); },
    };
  },
  check: function (q, answer) {
    var right = q.answer.slice().sort(function (a, b) { return a - b; });
    var given = Array.isArray(answer) ? answer.slice().sort(function (a, b) { return a - b; }) : [];
    var correct = given.length === right.length && given.every(function (index, at) { return index === right[at]; });
    return {
      correct: correct,
      shown: right.map(function (index) { return q.options[index]; }).join("; "),
    };
  },
});
