// The quiz type `match`: `pairs`, 2 to 8, of [left, right]; each left item gets a select of the
// right items, shuffled, and the answer is right only when every pair matches.
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
(function () {
  var style =
    ".match-list { display: grid; grid-template-columns: minmax(0, 1fr); gap: 0.6rem; margin: 0 0 1.25rem; }\n" +
    ".match-row { flex-wrap: wrap; align-items: center; justify-content: space-between; }\n" +
    ".match-row label { flex: 1 1 8rem; min-width: 0; overflow-wrap: anywhere; }\n" +
    ".match-row select { flex: 0 1 auto; min-width: 0; max-width: 100%; padding: 0.45rem 0.6rem; border: 1px solid var(--line);" +
    " border-radius: 6px; background: var(--bg); color: var(--text); font: inherit; }\n" +
    ".match-row select:disabled { opacity: 1; color: var(--text); }\n";

  function sides(pair) {
    return Array.isArray(pair) && pair.length === 2 && pair.every(function (side) { return typeof side === "string" && side.trim() !== ""; });
  }

  function twice(problems, list, name) {
    var seen = new Set();
    var named = new Set();
    list.forEach(function (item) {
      if (seen.has(item) && !named.has(item)) {
        problems.push(name + " item " + item + " is listed twice");
        named.add(item);
      }
      seen.add(item);
    });
  }

  registerQuizType({
    type: "match",
    label: "Match the pairs",
    validate: function (q) {
      var problems = [];
      var pairs = q.pairs;
      if (!Array.isArray(pairs) || pairs.length < 2 || pairs.length > 8) problems.push("pairs must be a list of 2 to 8");
      else if (!pairs.every(sides)) problems.push("each pair must be [left, right], both non-empty text");
      else {
        twice(problems, pairs.map(function (pair) { return pair[0]; }), "left");
        twice(problems, pairs.map(function (pair) { return pair[1]; }), "right");
      }
      return problems;
    },
    render: function (q, element) {
      if (!document.getElementById("quiz-type-style-match")) {
        var sheet = make("style", "", style);
        sheet.id = "quiz-type-style-match";
        document.head.appendChild(sheet);
      }
      var list = make("div", "match-list");
      var selects = q.pairs.map(function (pair, index) {
        var row = make("div", "choice match-row");
        var select = make("select");
        select.id = "match-" + q.id + "-" + index;
        var label = make("label", "", pair[0]);
        label.htmlFor = select.id;
        var none = make("option", "", "Choose");
        none.value = "";
        select.appendChild(none);
        shuffled(q.pairs.map(function (other, at) { return at; })).forEach(function (at) {
          var option = make("option", "", q.pairs[at][1]);
          option.value = String(at);
          select.appendChild(option);
        });
        row.appendChild(label);
        row.appendChild(select);
        list.appendChild(row);
        return select;
      });
      element.appendChild(list);
      return {
        read: function () {
          if (selects.some(function (select) { return select.value === ""; })) return null;
          return selects.map(function (select) { return Number(select.value); });
        },
        reveal: function () {
          selects.forEach(function (select, index) {
            select.parentNode.classList.add(Number(select.value) === index ? "right" : "wrong");
          });
        },
      };
    },
    check: function (q, answer) {
      var correct = Array.isArray(answer) && answer.length === q.pairs.length && answer.every(function (at, index) { return at === index; });
      return {
        correct: correct,
        shown: q.pairs.map(function (pair) { return pair[0] + " → " + pair[1]; }).join("; "),
      };
    },
  });
})();
