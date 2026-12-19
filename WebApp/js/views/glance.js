// One glance (DESIGN-one-glance.md, 2026-12-05): a project, or every machine, on one screen that answers in under five
// seconds whether it is working, who does what on which machine at which stage, and whether anything waits on you;
// a row opens in place to its detail (its goal, its last line, its terminal and chat) and what you can do from there.
// A design mock: drawn only with `?still&glance` (mock.js hands it its invented data), at `#/glance` (every machine)
// and `#/glance/<project>`; `?open=<task>` opens a row. Nothing here sends anything: an action says what it would do.

import * as kit from '../kit.js';
import { h } from '../dom.js';
import { t } from '../i18n.js';
import { taskNow, leadNow, machineNow, jobNow, sectionOf, stageOf, projectSentence, SECTIONS, SECTION_WORDS, STAGE_WORDS } from '../glance.js';

const href = (project, open) => '#/glance' + (project ? '/' + encodeURIComponent(project) : '') + (open ? '?open=' + encodeURIComponent(open) : '');

// The state as a word with its glyph and tone: never a colour alone.
export function stateMark(now) {
  return h('span', { class: `gl-state gl-tone-${now.tone}`, 'data-state': now.state },
    h('span', { class: 'gl-glyph', 'aria-hidden': 'true' }, now.glyph), h('span', { class: 'gl-word' }, now.word));
}

// What an action would do, said once it is clicked (the mock sends nothing).
// Each action: its button's word and what it would do.
const ACTIONS = {
  answer: ['glActAnswer', 'glDoAnswer'], accept: ['glActAccept', 'glDoAccept'], resume: ['glActResume', 'glDoResume'], restart: ['glActRestart', 'glDoRestart'],
  ask: ['glActAsk', 'glDoAsk'], check: ['glActCheck', 'glDoCheck'], message: ['glActMessage', 'glDoMessage'], stop: ['glActStop', 'glDoStop'],
};
function actions(item) {
  const said = h('p', { class: 'gl-said', role: 'status' });
  const act = (role, name) => kit.button(role, { size: 's', 'data-act': name, onclick: () => { said.textContent = t('glMockSent', { what: t(ACTIONS[name][1]) }); } }, t(ACTIONS[name][0]));
  const main = item.now.action && ACTIONS[item.now.action] ? item.now.action : null;
  const moving = item.now.state === 'working' || item.now.state === 'review';
  return h('div', { class: 'gl-acts' },
    h('div', { class: 'gl-act-row' }, main ? act('primary', main) : null, act('plain', 'message'), moving ? act('plain', 'stop') : null, main === 'restart' ? null : act('plain', 'restart')),
    said);
}

// A row's detail, one click away: its goal, its last line, where and since, its terminal and chat, what you can do.
function detail(item) {
  const fact = (label, ...value) => h('div', { class: 'gl-fact' }, h('dt', null, label), h('dd', null, ...value));
  const task = item.task;
  const job = task.job ? jobNow({ ...task.job, machine: task.job.machine }) : null;
  return kit.unfold({ class: 'gl-detail' },
    h('dl', { class: 'gl-facts' },
      fact(t('glGoal'), task.goal || t('glNoGoal')),
      fact(t('glNow'), item.now.line),
      fact(t('glLastLine'), task.last ? h('code', { class: 'gl-last' }, task.last) : t('glNoLast')),
      job ? fact(t('glJob'), job.line) : null,
      item.now.next ? fact(t('glNext'), item.now.next) : null),
    h('div', { class: 'gl-open' }, kit.button('quiet', { size: 's' }, t('glTerminal')), kit.button('quiet', { size: 's' }, t('glChat'))),
    actions(item));
}

// A row: its glyph and word, its title, its line, and where and since; a link that opens it in place.
function row(item, { project, open, showProject = false, showWhere = true }) {
  const meta = [showProject ? item.projectName : null, showWhere && item.where ? t('glOn', { where: item.where }) : null, item.now.since && !['merged', 'ended'].includes(item.now.state) ? t('glFor', { d: item.now.since }) : null].filter(Boolean).join(' · ');
  const isOpen = open && open === item.task?.slug;
  return h('li', { class: 'gl-item' + (isOpen ? ' open' : ''), 'data-section': sectionOf(item.now) },
    h('a', { class: 'gl-row', href: isOpen ? href(project) : href(project, item.task?.slug), 'aria-expanded': String(!!isOpen) },
      stateMark(item.now),
      h('span', { class: 'gl-title' }, item.title),
      h('span', { class: 'gl-line' }, item.now.line),
      meta ? h('span', { class: 'gl-meta' }, meta) : null),
    isOpen && item.task ? detail(item) : null);
}

// The tasks set aside, grouped by why: the reason once, in the holder's words, then the names.
function asideGroups(items) {
  const groups = new Map();
  for (const item of items) {
    const key = item.now.line;
    if (!groups.has(key)) groups.set(key, { now: item.now, items: [] });
    groups.get(key).items.push(item);
  }
  return [...groups.values()].map((group) => h('li', { class: 'gl-item gl-aside', 'data-section': 'aside' },
    h('div', { class: 'gl-row' }, stateMark(group.now),
      h('span', { class: 'gl-title' }, group.items.map((one) => one.title).join(' · ')),
      h('span', { class: 'gl-line' }, group.now.line),
      h('span', { class: 'gl-meta' }, [t('glTasksN', { n: group.items.length }), group.now.since ? t('glFor', { d: group.now.since }) : null].filter(Boolean).join(' · '))),
    h('div', { class: 'gl-aside-acts' }, kit.button('quiet', { size: 's', onclick: (event) => { event.currentTarget.textContent = t('glMockSent', { what: t('glDoResumeMany') }); } }, t('glActResumeMany')))));
}

// Where a task's agent runs now: its job's machine, its verifier's while in review, else its own.
function machineOf(task, now) {
  if (task.job?.machine) return task.job.machine;
  if (now.state === 'review') return task.review?.where || task.where;
  return now.where || task.where || null;
}

// A project's items: each task with its `now`, its machine, its project's name.
export function projectItems(project, at = Date.now()) {
  const titles = Object.fromEntries(project.tasks.map((task) => [task.slug, task.title]));
  return project.tasks.map((task) => {
    const now = taskNow(task, { cards: project.cards || [], titles, now: at, project: project.project || null });
    return { task, now, title: task.title, where: machineOf(task, now), projectName: project.name, project: project.project };
  });
}

// The flow: how many tasks at each of the five stages, and how many set aside, in one line.
function flow(items) {
  const counts = [0, 0, 0, 0, 0];
  let aside = 0;
  for (const item of items) {
    if (item.now.state === 'hold') aside += 1;
    else counts[stageOf(item.task, item.now) - 1] += 1;
  }
  const stages = counts.map((n, i) => h('span', { class: 'gl-stage' + (n ? ' has' : '') }, h('b', null, String(n)), ' ', t(STAGE_WORDS[i])));
  const parts = [];
  stages.forEach((stage, i) => { if (i) parts.push(h('span', { class: 'gl-arrow', 'aria-hidden': 'true' }, '→')); parts.push(stage); });
  return h('p', { class: 'gl-flow', 'aria-label': t('glFlow') }, ...parts, aside ? h('span', { class: 'gl-flow-aside' }, t('glAsideN', { n: aside })) : null);
}

// The lead's line: what it is doing in its own words, where, since, what of it waits on you, and its session.
function leadLine(project, at) {
  const now = leadNow(project.lead, at);
  const asks = now.asks && !now.you ? h('span', { class: 'gl-lead-asks' }, t('glLeadAsksToo', { n: now.asks })) : null;
  return h('div', { class: 'gl-lead' }, stateMark(now),
    h('span', { class: 'gl-title' }, t('glLead')),
    h('span', { class: 'gl-line' }, now.line, asks ? ' ' : null, asks),
    h('span', { class: 'gl-meta' }, [project.lead.where ? t('glOn', { where: project.lead.where }) : null, now.since ? t('glFor', { d: now.since }) : null].filter(Boolean).join(' · ')),
    kit.button('quiet', { size: 's', class: 'gl-lead-open' }, t('glOpenLead')));
}

function section(key, rows, count = rows.length) {
  if (!rows.length) return null;
  return h('section', { class: `gl-section gl-sec-${key}`, 'aria-label': t(SECTION_WORDS[key]) },
    kit.sectionTitle('h2', {}, `${t(SECTION_WORDS[key])} · ${count}`), h('ul', { class: 'gl-list' }, ...rows));
}

function projectPage(data, project, open, at) {
  const items = projectItems(project, at);
  const machines = new Set(items.filter((item) => sectionOf(item.now) === 'moving').map((item) => item.where).concat(project.lead.where ? [project.lead.where] : []));
  const by = Object.fromEntries(SECTIONS.map((key) => [key, items.filter((item) => sectionOf(item.now) === key)]));
  return h('div', { class: 'gl-page' },
    h('header', { class: 'gl-head' }, h('h1', { class: 'gl-name' }, project.name), h('p', { class: 'gl-sentence' }, projectSentence(items, machines.size))),
    leadLine(project, at),
    flow(items),
    section('you', by.you.map((item) => row(item, { project: project.project, open }))),
    section('moving', by.moving.map((item) => row(item, { project: project.project, open }))),
    section('waiting', by.waiting.map((item) => row(item, { project: project.project, open }))),
    section('aside', asideGroups(by.aside), by.aside.length),
    section('done', by.done.map((item) => row(item, { project: project.project, open }))));
}

// A machine's card: its name (and whether it is this one, or reached through the gate), its state in words, and what
// runs on it now, each with its project.
function machineCard(machine, items, leads, at) {
  const now = machineNow(machine, at);
  const here = items.filter((item) => item.where === machine.name && ['you', 'moving', 'waiting'].includes(sectionOf(item.now)));
  const leadRows = leads.filter((one) => one.lead.where === machine.name).map((one) => {
    const lead = leadNow(one.lead, at);
    return h('li', { class: 'gl-item' }, h('a', { class: 'gl-row', href: href(one.project) }, stateMark(lead),
      h('span', { class: 'gl-title' }, t('glLeadOf', { project: one.name })), h('span', { class: 'gl-line' }, lead.line)));
  });
  const jobs = machine.jobs || [];
  const finished = jobs.filter((job) => job.state === 'done').length;
  return h('section', { class: 'gl-machine', 'data-machine': machine.name, 'aria-label': machine.name },
    h('div', { class: 'gl-machine-head' },
      h('h2', { class: 'gl-machine-name' }, machine.name),
      h('span', { class: 'gl-machine-via' }, machine.via === 'gate' ? t('glViaGate') : t('glViaNode')),
      stateMark(now)),
    h('p', { class: 'gl-machine-line' }, now.line, now.waiting ? ' ' + t('glMachineWaiting', { n: now.waiting }) : ''),
    h('ul', { class: 'gl-list' }, ...leadRows, ...here.map((item) => row(item, { project: item.project, open: null, showProject: true, showWhere: false }))),
    !leadRows.length && !here.length ? kit.empty({}, t('glNothingHere')) : null,
    finished ? h('p', { class: 'gl-machine-foot' }, t('glJobsFinished', { n: finished })) : null);
}

function nodePage(data, at) {
  const items = data.projects.flatMap((project) => projectItems(project, at));
  const leads = data.projects;
  // What needs you: the tasks', and a lead's own failure (its questions are its tasks' rows already).
  const you = [...items.filter((item) => item.now.you)];
  const leadsYou = leads.map((one) => ({ one, now: leadNow(one.lead, at) })).filter(({ now }) => now.you && now.state === 'failed');
  const downs = data.machines.filter((machine) => machine.reach === 'down');
  const moving = new Set(items.filter((item) => sectionOf(item.now) === 'moving').map((item) => item.where));
  return h('div', { class: 'gl-page' },
    h('header', { class: 'gl-head' }, h('h1', { class: 'gl-name' }, t('glEverything')),
      h('p', { class: 'gl-sentence' }, projectSentence(items, moving.size))),
    section('you', [...you.map((item) => row(item, { project: item.project, open: null, showProject: true })),
      ...leadsYou.map(({ one, now: lead }) => h('li', { class: 'gl-item' }, h('a', { class: 'gl-row', href: href(one.project) }, stateMark(lead),
        h('span', { class: 'gl-title' }, t('glLeadOf', { project: one.name })), h('span', { class: 'gl-line' }, lead.line)))),
      ...downs.map((machine) => h('li', { class: 'gl-item' }, h('div', { class: 'gl-row' }, stateMark(machineNow(machine, at)), h('span', { class: 'gl-title' }, machine.name))))]),
    h('section', { class: 'gl-section gl-machines-section', 'aria-label': t('glMachines') }, kit.sectionTitle('h2', {}, t('glMachines')),
      h('div', { class: 'gl-machines' }, ...data.machines.map((machine) => machineCard(machine, items, leads, at)))),
    h('section', { class: 'gl-section', 'aria-label': t('glProjects') }, kit.sectionTitle('h2', {}, t('glProjects')),
      h('ul', { class: 'gl-list' }, ...data.projects.map((project) => {
        const own = projectItems(project, at);
        const places = new Set(own.filter((item) => sectionOf(item.now) === 'moving').map((item) => item.where));
        return h('li', { class: 'gl-item gl-project' }, h('a', { class: 'gl-row', href: href(project.project) },
          stateMark(leadNow(project.lead, at)), h('span', { class: 'gl-title' }, project.name), h('span', { class: 'gl-line' }, projectSentence(own, places.size))),
        flow(own));
      }))));
}

// The view: its tabs (every machine, each project), the mock's note, and the page the route names.
export function glanceView(app, data, { now = () => Date.now() } = {}) {
  const el = h('div', { class: 'glance', hidden: true });
  function render(route) {
    const project = route.id ? data.projects.find((one) => one.project === route.id) : null;
    const tab = (to, words, current) => h('a', { class: 'gl-tab' + (current ? ' current' : ''), href: href(to), 'aria-current': current ? 'page' : null }, words);
    el.replaceChildren(
      h('nav', { class: 'gl-tabs', 'aria-label': t('glTabs') }, tab(null, t('glEverything'), !project),
        ...data.projects.map((one) => tab(one.project, one.name, project === one))),
      h('p', { class: 'gl-mock-note', role: 'note' }, t('glMockNote')),
      project ? projectPage(data, project, route.open, now()) : nodePage(data, now()));
  }
  return { el, render };
}
