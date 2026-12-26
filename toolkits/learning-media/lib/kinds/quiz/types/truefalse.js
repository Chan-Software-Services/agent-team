// The quiz type `truefalse`: a statement, `answer` true or false.
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
registerQuizType({
  type: "truefalse",
  label: "True or false",
  validate: function (q) {
    return typeof q.answer === "boolean" ? [] : ["answer must be true or false"];
  },
  render: function (q, element) {
    // Always True then False, never shuffled, so 1 is True and 2 is False.
    var controls = choiceControls(element, ["True", "False"], { shuffle: false });
    return {
      read: function () {
        var picked = controls.read();
        return picked.length === 1 ? picked[0] === 0 : null;
      },
      reveal: function () { controls.reveal([q.answer ? 0 : 1]); },
    };
  },
  check: function (q, answer) {
    return { correct: answer === q.answer, shown: q.answer ? "True" : "False" };
  },
});
