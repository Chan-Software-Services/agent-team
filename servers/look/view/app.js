// The team's page around an opened prototype. The link's key leaves the address for this tab's
// storage, and each press of an option asks for an address of its page that answers once, in a new
// frame: a frame that moved would put an address already used in the tab's history.
const bar = document.getElementById("options");
const words = document.getElementById("words");
const stage = document.getElementById("stage");

const ENDED = "This link has ended. Ask for a new one in Discord.";
const GONE = "The prototype does not answer. It may have been closed: ask for a new link in Discord.";

let presses = 0;

function takeKey() {
  const key = location.hash.slice(1);
  if (!key) return;
  sessionStorage.setItem("key", key);
  sessionStorage.removeItem("option");
  history.replaceState(null, "", location.pathname + location.search);
}

// The server's answer, or null once the words say why there is none.
async function ask(path) {
  const key = sessionStorage.getItem("key");
  const answer = key && await fetch(path, { headers: { "Look-Key": key } }).catch(() => null);
  if (answer?.ok) return answer.json();
  words.textContent = !key || answer?.status === 401 ? ENDED : GONE;
  return null;
}

// Two quick presses may be answered in either order, and the last press is the one meant.
async function show(option) {
  presses += 1;
  const press = presses;
  const once = await ask(`/once?option=${encodeURIComponent(option)}`);
  if (!once || press !== presses) return;
  const frame = document.createElement("iframe");
  frame.setAttribute("sandbox", "allow-scripts");
  frame.title = `Option ${option}`;
  frame.src = once.address;
  stage.replaceChildren(frame);
  words.textContent = "";
  sessionStorage.setItem("option", option);
  for (const button of bar.children) {
    button.setAttribute("aria-pressed", String(button.textContent === option));
  }
}

async function start() {
  takeKey();
  const status = await ask("/status");
  if (!status) return;
  bar.replaceChildren(...status.options.map((option) => {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = option;
    button.setAttribute("aria-pressed", "false");
    button.addEventListener("click", () => show(option));
    return button;
  }));
  const last = sessionStorage.getItem("option");
  await show(status.options.includes(last) ? last : status.option);
}

window.addEventListener("hashchange", () => {
  if (location.hash.length > 1) start();
});
start();
