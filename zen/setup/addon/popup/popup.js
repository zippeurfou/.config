"use strict";

const $ = id => document.getElementById(id);
function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}

let planJson = null;
let running = false;

async function loadPlan() {
  // plan.json sits in the add-on folder and is not published; build_plan.py puts it there.
  const response = await fetch(browser.runtime.getURL("plan.json")).catch(() => null);
  if (!response?.ok) {
    throw new Error("plan.json is not in the add-on folder. Run build_plan.py, then reload the add-on.");
  }
  return response.text();
}

function setMessage(text, className = "") {
  $("message").replaceChildren(el("div", { className, textContent: text }));
}

function updateCount() {
  const ticked = document.querySelectorAll("input.item:checked").length;
  $("count").textContent = `${ticked} change(s) ticked`;
  $("apply").disabled = running || !ticked;
  $("refresh").disabled = running;
}

function renderStep(step) {
  const section = el("section");
  const master = el("input", { type: "checkbox" });
  section.append(el("h2", {}, el("label", {}, master, el("span", { textContent: `${step.n}. ${step.title}` }))));
  if (step.error) {
    section.append(el("div", { className: "error", textContent: `Cannot preview this step: ${step.error}` }));
  }
  // A refused change is shown with its reason and cannot be ticked.
  const rows = step.items.map(item => {
    const box = el("input", { type: "checkbox", className: "item", checked: !item.refused, disabled: !!item.refused });
    box.dataset.key = item.key;
    const row = el("li", { className: item.danger ? "danger" : "" }, el("label", {}, box, el("span", { textContent: item.text })));
    for (const line of item.details) row.append(el("div", { className: "detail", textContent: line }));
    if (item.refused) row.append(el("div", { className: "error", textContent: `Refused: ${item.refused}.` }));
    return { box, row };
  });
  const boxes = rows.map(entry => entry.box).filter(box => !box.disabled);
  if (rows.length) {
    section.append(el("ul", {}, ...rows.map(entry => entry.row)));
  } else if (!step.error) {
    section.append(el("div", { className: "muted", textContent: "Nothing to do." }));
  }
  for (const note of step.notes) section.append(el("div", { className: "note", textContent: note }));

  const sync = () => {
    const on = boxes.filter(box => box.checked).length;
    master.checked = on > 0 && on === boxes.length;
    master.indeterminate = on > 0 && on < boxes.length;
    updateCount();
  };
  master.disabled = !boxes.length;
  master.addEventListener("change", () => {
    boxes.forEach(box => (box.checked = master.checked));
    sync();
  });
  boxes.forEach(box => box.addEventListener("change", sync));
  sync();
  return section;
}

function renderResults(run, heading) {
  const box = $("results");
  box.replaceChildren(el("strong", { textContent: heading }));
  for (const result of run.results) {
    const bad = result.status == "failed" || result.status == "incomplete";
    const className = bad ? "error" : result.status == "done" ? "ok" : "muted";
    const counts = [`${result.done.length} applied`];
    if (result.unticked) counts.push(`${result.unticked} left unticked`);
    box.append(el("div", { className, textContent: `${result.n}. ${result.title}: ${result.status} (${counts.join(", ")})` }));
    if (result.failed) {
      const text = `Failed at: ${result.failed.text}. Reason: ${result.failed.error}. ${result.notRun} later change(s) of this step were not run.`;
      box.append(el("div", { className: "note", textContent: text }));
    }
    for (const entry of result.blocked) {
      box.append(el("div", { className: "note", textContent: `Skipped: ${entry.text} Reason: ${entry.error}.` }));
    }
    for (const entry of result.refused) {
      box.append(el("div", { className: "note", textContent: `Refused: ${entry.text} Reason: ${entry.error}.` }));
    }
    for (const text of result.pending) box.append(el("div", { className: "note", textContent: `Still pending: ${text}` }));
  }
  for (const text of run.warnings ?? []) box.append(el("div", { className: "error", textContent: `Warning: ${text}` }));
  box.append(el("div", { className: "muted", textContent: "Every action is logged in the Browser Console (Cmd+Shift+J), filter on zen-setup." }));
}

async function refresh() {
  setMessage("Reading Zen's state...");
  try {
    planJson = await loadPlan();
    const state = await browser.zenSetup.inspect(planJson);
    if (state.error) throw new Error(state.error);
    $("env").replaceChildren(...state.env.map(line => el("div", { textContent: line })));
    $("steps").replaceChildren(...state.steps.map(renderStep));
    const pending = state.steps.reduce((sum, step) => sum + step.items.length, 0);
    const broken = state.steps.some(step => step.error);
    if (pending || broken) setMessage("Review the changes below. Nothing happens until you press Apply.");
    else setMessage("Nothing to do: Zen already matches the plan.", "ok");
  } catch (e) {
    $("steps").replaceChildren();
    setMessage(e.message, "error");
  }
  updateCount();
}

$("refresh").addEventListener("click", refresh);
$("apply").addEventListener("click", async () => {
  const keys = [...document.querySelectorAll("input.item:checked")].map(box => box.dataset.key);
  running = true;
  updateCount();
  setMessage(`Applying ${keys.length} change(s)...`);
  let run;
  try {
    run = await browser.zenSetup.apply(planJson, keys);
  } catch (e) {
    run = { error: e.message };
  }
  running = false;
  if (run.error) $("results").replaceChildren(el("div", { className: "error", textContent: `Apply failed: ${run.error}` }));
  else renderResults(run, "This run");
  await refresh();
});

(async () => {
  // The popup can close while a run is going (a page asking to confirm leaving, for example).
  // The run finishes in the parent process; its summary is shown here when the popup reopens.
  const last = await browser.zenSetup.lastRun().catch(() => null);
  if (last) renderResults(last, `Last run, ${new Date(last.at).toLocaleTimeString()}`);
  await refresh();
})();
