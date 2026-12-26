// The quiz page's engine, a classic script inlined into every built quiz before the type scripts.
// Adapted from ds-vibe/html-explainer (commit 9b5bb056), its quiz rules: one question at a time,
// the verdict in words, the right option marked, a one-line why, a tally and a retry.
// Copyright (c) 2026 Derek Schwede, MIT licence; NOTICE.md holds it.
//
// It stores nothing: no storage of any kind and no request, so a reload starts afresh.
// A type script calls registerQuizType({ type, label, validate, render, check }); its render may
// use shuffled() and choiceControls() below, and its returned object may hold reveal(), which the
// engine calls once the answer is checked, to mark the right answer in the controls.
"use strict";

var quizTypes = {};

function registerQuizType(definition) {
  quizTypes[definition.type] = definition;
}

// A copy of the list in a random order (Fisher-Yates).
function shuffled(items) {
  var copy = items.slice();
  for (var i = copy.length - 1; i > 0; i -= 1) {
    var j = Math.floor(Math.random() * (i + 1));
    var held = copy[i];
    copy[i] = copy[j];
    copy[j] = held;
  }
  return copy;
}

function make(tag, className, text) {
  var element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

// Buttons for options, one per label, in a shuffled order when asked; each carries its option's
// index (data-option) and the number key that picks it (data-pick). read() gives the picked
// indexes in option order; reveal(right) marks the right ones and any wrong pick.
function choiceControls(element, labels, settings) {
  var multiple = Boolean(settings && settings.multiple);
  var order = labels.map(function (label, index) { return index; });
  if (settings && settings.shuffle) order = shuffled(order);
  var list = make("div", "choices");
  list.setAttribute("role", "group");
  var buttons = order.map(function (index, position) {
    var button = make("button", "choice");
    button.type = "button";
    button.dataset.option = String(index);
    button.dataset.pick = String(position + 1);
    button.setAttribute("aria-pressed", "false");
    button.appendChild(make("span", "key", String(position + 1)));
    button.appendChild(make("span", "label", labels[index]));
    button.addEventListener("click", function () {
      var on = button.getAttribute("aria-pressed") !== "true";
      if (!multiple) buttons.forEach(function (other) { other.setAttribute("aria-pressed", "false"); });
      button.setAttribute("aria-pressed", multiple ? String(on) : "true");
    });
    list.appendChild(button);
    return button;
  });
  element.appendChild(list);
  return {
    read: function () {
      return buttons
        .filter(function (button) { return button.getAttribute("aria-pressed") === "true"; })
        .map(function (button) { return Number(button.dataset.option); })
        .sort(function (a, b) { return a - b; });
    },
    reveal: function (right) {
      buttons.forEach(function (button) {
        var index = Number(button.dataset.option);
        if (right.indexOf(index) >= 0) button.classList.add("right");
        else if (button.getAttribute("aria-pressed") === "true") button.classList.add("wrong");
      });
    },
  };
}

function startQuiz() {
  var root = document.getElementById("quiz");
  var quiz = JSON.parse(document.getElementById("quiz-data").textContent);
  var state = null;

  function show(screen) {
    root.replaceChildren(screen);
    screen.focus({ preventScroll: true });
    window.scrollTo(0, 0);
  }

  function button(text, kind, action) {
    var element = make("button", kind, text);
    element.type = "button";
    element.dataset.action = action;
    return element;
  }

  function begin() {
    state = {
      order: quiz.shuffle.questions ? shuffled(quiz.questions) : quiz.questions.slice(),
      index: 0,
      score: 0,
      missed: [],
      screen: "question",
    };
    showQuestion();
  }

  function showStart() {
    state = { screen: "start" };
    var screen = make("section", "screen start");
    screen.tabIndex = -1;
    screen.appendChild(make("h1", "title", quiz.title));
    if (quiz.description) screen.appendChild(make("p", "description", quiz.description));
    var count = quiz.questions.length;
    screen.appendChild(make("p", "count", count + (count === 1 ? " question" : " questions")));
    var start = button("Start", "primary", "start");
    start.addEventListener("click", begin);
    screen.appendChild(start);
    show(screen);
  }

  function showQuestion() {
    var question = state.order[state.index];
    var type = quizTypes[question.type];
    var total = state.order.length;
    var screen = make("section", "screen question");
    screen.tabIndex = -1;
    screen.dataset.questionId = question.id;
    screen.dataset.type = question.type;
    screen.appendChild(make("p", "position", "Question " + (state.index + 1) + " of " + total));
    var progress = make("div", "progress");
    progress.setAttribute("role", "progressbar");
    progress.setAttribute("aria-valuemin", "0");
    progress.setAttribute("aria-valuemax", String(total));
    progress.setAttribute("aria-valuenow", String(state.index));
    var bar = make("div", "bar");
    bar.style.width = (100 * state.index) / total + "%";
    progress.appendChild(bar);
    screen.appendChild(progress);
    screen.appendChild(make("p", "kind", type.label));
    screen.appendChild(make("h2", "prompt", question.prompt));
    var area = make("div", "answer");
    screen.appendChild(area);
    var feedback = make("div", "feedback");
    feedback.hidden = true;
    feedback.setAttribute("aria-live", "polite");
    screen.appendChild(feedback);
    var actions = make("div", "actions");
    var check = button("Check", "primary", "check");
    check.disabled = true;
    actions.appendChild(check);
    screen.appendChild(actions);
    show(screen);

    var handle = type.render(question, area, Boolean(quiz.shuffle.options));
    var answered = function () {
      var answer = handle.read();
      return answer !== null && !(Array.isArray(answer) && answer.length === 0);
    };
    var update = function () { check.disabled = state.checked || !answered(); };
    ["click", "input", "change"].forEach(function (name) { area.addEventListener(name, update); });
    state.checked = false;

    state.check = function () {
      if (state.checked || !answered()) return;
      state.checked = true;
      var result = type.check(question, handle.read());
      area.querySelectorAll("button, input, select, textarea").forEach(function (control) { control.disabled = true; });
      if (handle.reveal) handle.reveal(result);
      screen.classList.add(result.correct ? "is-right" : "is-wrong");
      feedback.appendChild(make("p", "verdict", result.correct ? "Correct" : "Not quite"));
      if (result.correct) state.score += 1;
      else {
        feedback.appendChild(make("p", "shown", "Answer: " + result.shown));
        state.missed.push({ prompt: question.prompt, shown: result.shown });
      }
      feedback.appendChild(make("p", "explanation", question.explanation));
      if (question.source) feedback.appendChild(make("p", "source", "Source: " + question.source));
      feedback.hidden = false;
      var last = state.index === state.order.length - 1;
      var next = button(last ? "See score" : "Next", "primary", "next");
      next.addEventListener("click", state.next);
      actions.replaceChildren(next);
      next.focus({ preventScroll: true });
    };
    state.next = function () {
      if (!state.checked) return;
      state.index += 1;
      if (state.index < state.order.length) showQuestion();
      else showScore();
    };
    check.addEventListener("click", state.check);
  }

  function showScore() {
    state.screen = "score";
    var screen = make("section", "screen score");
    screen.tabIndex = -1;
    screen.appendChild(make("h1", "result", "Score: " + state.score + " of " + state.order.length));
    screen.appendChild(make("h2", "missed-heading", "Missed"));
    if (state.missed.length === 0) screen.appendChild(make("p", "missed-none", "None"));
    else {
      var list = make("ul", "missed");
      state.missed.forEach(function (miss) {
        var item = make("li");
        item.appendChild(make("p", "prompt", miss.prompt));
        item.appendChild(make("p", "shown", "Answer: " + miss.shown));
        list.appendChild(item);
      });
      screen.appendChild(list);
    }
    var again = button("Take again", "primary", "again");
    again.addEventListener("click", begin);
    screen.appendChild(again);
    show(screen);
    again.focus({ preventScroll: true });
  }

  document.addEventListener("keydown", function (event) {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    var target = event.target;
    var typing = target && /^(INPUT|TEXTAREA|SELECT)$/.test(target.tagName);
    if (state.screen === "start" && event.key === "Enter") {
      event.preventDefault();
      begin();
    } else if (state.screen === "question" && event.key === "Enter") {
      event.preventDefault();
      if (state.checked) state.next();
      else state.check();
    } else if (state.screen === "question" && /^[1-9]$/.test(event.key) && !typing && !state.checked) {
      var pick = root.querySelector('.answer [data-pick="' + event.key + '"]');
      if (pick && !pick.disabled) {
        event.preventDefault();
        pick.click();
      }
    }
  });

  showStart();
}
