// The quiz type `order`: `items`, 2 to 8, in the right order, shown shuffled and never already in
// order; each row has "Up" and "Down" buttons, and the answer is right only in the given order.
// A classic script: the built page runs it after the engine, and Node runs it with vm to validate
// and mark a quiz, so validate and check use nothing of the page.
(function () {
  var style =
    ".order-list { display: grid; gap: 0.6rem; margin: 0 0 1.25rem; padding: 0; list-style: none; }\n" +
    ".order-item { align-items: center; }\n" +
    ".order-item .order-number { flex: none; min-width: 1.6rem; color: var(--muted); font-size: 0.875rem; text-align: center; }\n" +
    ".order-item .label { flex: 1; min-width: 0; }\n" +
    ".order-item .moves { display: flex; flex: none; gap: 0.4rem; }\n" +
    ".order-item .moves button:disabled { opacity: 0.4; }\n" +
    ".order-status { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }\n";

  function inOrder(order) {
    return order.every(function (item, position) { return item === position; });
  }

  registerQuizType({
    type: "order",
    label: "Put in order",
    validate: function (q) {
      var problems = [];
      var items = q.items;
      if (!Array.isArray(items) || items.length < 2 || items.length > 8) problems.push("items must be a list of 2 to 8");
      else if (!items.every(function (item) { return typeof item === "string" && item.trim() !== ""; })) problems.push("each item must be non-empty text");
      else {
        var seen = new Set();
        var named = new Set();
        items.forEach(function (item) {
          if (seen.has(item) && !named.has(item)) {
            problems.push("item " + item + " is listed twice");
            named.add(item);
          }
          seen.add(item);
        });
      }
      return problems;
    },
    render: function (q, element) {
      if (!document.getElementById("quiz-type-style-order")) {
        var sheet = make("style", "", style);
        sheet.id = "quiz-type-style-order";
        document.head.appendChild(sheet);
      }
      var total = q.items.length;
      var start = q.items.map(function (item, index) { return index; });
      var order = shuffled(start);
      while (inOrder(order)) order = shuffled(start);
      var moved = false;
      var list = make("ol", "order-list");
      var status = make("p", "order-status");
      status.setAttribute("aria-live", "polite");

      var rows = order.map(function (index) {
        var row = make("li", "choice order-item");
        row.dataset.item = String(index);
        row.appendChild(make("span", "order-number"));
        row.appendChild(make("span", "label", q.items[index]));
        var moves = make("span", "moves");
        ["up", "down"].forEach(function (way) {
          var button = make("button", "secondary", way === "up" ? "Up" : "Down");
          button.type = "button";
          button.dataset.move = way;
          button.setAttribute("aria-label", (way === "up" ? "Up, " : "Down, ") + q.items[index]);
          button.addEventListener("click", function () { move(row, way); });
          moves.appendChild(button);
        });
        row.appendChild(moves);
        return row;
      });

      // Numbers the rows and turns off the first row's Up and the last row's Down.
      function settle() {
        Array.prototype.forEach.call(list.children, function (row, position) {
          row.querySelector(".order-number").textContent = String(position + 1);
          row.querySelector('[data-move="up"]').disabled = position === 0;
          row.querySelector('[data-move="down"]').disabled = position === total - 1;
        });
      }

      function move(row, way) {
        var other = way === "up" ? row.previousElementSibling : row.nextElementSibling;
        if (!other) return;
        list.insertBefore(row, way === "up" ? other : other.nextElementSibling);
        moved = true;
        settle();
        var position = Array.prototype.indexOf.call(list.children, row);
        status.textContent = q.items[Number(row.dataset.item)] + ", position " + (position + 1) + " of " + total;
        // Moving the row took the focus off its button: give it back, or to the other one at an end.
        var same = row.querySelector('[data-move="' + way + '"]');
        (same.disabled ? row.querySelector('[data-move="' + (way === "up" ? "down" : "up") + '"]') : same).focus({ preventScroll: true });
      }

      rows.forEach(function (row) { list.appendChild(row); });
      settle();
      element.appendChild(list);
      element.appendChild(status);
      return {
        read: function () {
          if (!moved) return null;
          return Array.prototype.map.call(list.children, function (row) { return Number(row.dataset.item); });
        },
        reveal: function () {
          Array.prototype.forEach.call(list.children, function (row, position) {
            row.classList.add(Number(row.dataset.item) === position ? "right" : "wrong");
          });
        },
      };
    },
    check: function (q, answer) {
      var correct = Array.isArray(answer) && answer.length === q.items.length && inOrder(answer);
      return { correct: correct, shown: q.items.join("; ") };
    },
  });
})();
