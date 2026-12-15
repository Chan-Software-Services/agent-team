// The quiz type `typed`: a text box, `answer` a list of accepted answers, at least one; the typed
// text and each accepted one are compared after Unicode NFC, trimming, one space for each run of
// spaces and, unless `case_sensitive` is true, lower case.
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
(function () {
  var style =
    ".typed-input { display: block; width: 100%; max-width: 28rem; margin: 0 0 1.25rem; padding: 0.65rem 0.8rem;" +
    " border: 1px solid var(--line); border-radius: var(--radius); background: var(--surface); color: var(--text); font: inherit; }\n" +
    ".typed-input:disabled { opacity: 1; color: var(--text); }\n" +
    ".typed-input.right { border-color: var(--right); background: var(--right-bg); }\n" +
    ".typed-input.wrong { border-color: var(--wrong); background: var(--wrong-bg); }\n";

  function normalized(text, caseSensitive) {
    var plain = String(text).normalize("NFC").trim().replace(/\s+/g, " ");
    return caseSensitive ? plain : plain.toLowerCase();
  }

  registerQuizType({
    type: "typed",
    label: "Type the answer",
    validate: function (q) {
      var problems = [];
      if (!Array.isArray(q.answer) || q.answer.length === 0) problems.push("answer must be a list of at least one accepted answer");
      else if (!q.answer.every(function (one) { return typeof one === "string" && one.trim() !== ""; })) problems.push("each accepted answer must be non-empty text");
      else {
        // The page shows the first one trimmed, so one with spaces around it reads as another.
        q.answer.forEach(function (one) {
          if (one !== one.trim()) problems.push("accepted answer " + JSON.stringify(one) + " must have no spaces around it");
        });
      }
      if (q.case_sensitive !== undefined && typeof q.case_sensitive !== "boolean") problems.push("case_sensitive, when there is one, must be true or false");
      return problems;
    },
    render: function (q, element) {
      if (!document.getElementById("quiz-type-style-typed")) {
        var sheet = make("style", "", style);
        sheet.id = "quiz-type-style-typed";
        document.head.appendChild(sheet);
      }
      var input = make("input", "typed-input");
      input.type = "text";
      input.autocomplete = "off";
      input.spellcheck = false;
      input.setAttribute("autocapitalize", "off");
      input.setAttribute("aria-label", "Your answer");
      element.appendChild(input);
      input.focus({ preventScroll: true });
      return {
        read: function () { return input.value.trim() === "" ? null : input.value; },
        reveal: function (result) { input.classList.add(result.correct ? "right" : "wrong"); },
      };
    },
    check: function (q, answer) {
      var caseSensitive = q.case_sensitive === true;
      var given = typeof answer === "string" ? normalized(answer, caseSensitive) : null;
      var correct = given !== null && given !== "" && q.answer.some(function (one) { return normalized(one, caseSensitive) === given; });
      return { correct: correct, shown: q.answer[0] };
    },
  });
})();
