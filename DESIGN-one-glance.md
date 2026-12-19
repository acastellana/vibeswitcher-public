# One glance: what is happening, on every machine, without reading

2026-12-05, after a day of using the page on a real project. The owner's direction: "If it's blocking it's blocking.
Why is it blocking, or is it waiting for something, or is it just put aside? … see how all the different agents on the
different computers are working together, the stages that they are in, … while retaining the capability to go in and
look into the detail and also even intervene." The mock: `WebApp/serve.sh 8797`, then
`http://127.0.0.1:8797/?still&glance#/glance` (every machine) and its tabs; screenshots in `WebApp/shots/glance/`.

## (a) The states: a closed list, each a word and a line

Everything a task, a session, a lead, a machine or a gate job does is one of twelve states (`WebApp/js/glance.js`,
`STATES`). Each is drawn as **glyph + word**, with **one line** under it that carries what the state must carry. No
state is ever a colour alone, and a missing fact is said ("with no reason given"), never left blank.

| State | Word | Its line, and what it must carry | Tone |
| --- | --- | --- | --- |
| working ▶ | Working | what it does (its agent's own words), **where**, **since** | blue |
| review ◎ | In review | "A verifier checks its work", **where**, since | blue |
| waiting ◷ | Waiting | **for what exactly**: a free slot on *machine* (and why: "its load 53 is over its limit 48"), "*task* to merge first", your answer (the question itself), its merge's tests on *machine*, *machine* to answer, its turn ("Queued: starts after *task*"), the usage limit (until when) | grey; **warm when it waits on you** |
| hold ‖ | On hold | **by whom and why, in their words**: "On hold by the lead: The survey found few people would use these." | grey |
| blocked ⊘ | Blocked | **on what**, and **the one action that unblocks it**, and whose action that is | grey; warm when the action is yours |
| ready ⇥ | Ready to merge | who merges it next ("the lead merges it next", or your Accept) | grey |
| merged ✓ | Merged | when ("Merged 50m ago"), into what if folded | green |
| failed ✕ | Failed | **why**, and who decides next | grey; warm when it's yours |
| idle ○ | Idle | why it has nothing to do ("until you give it a goal") | grey |
| ended – | Ended / Dropped / Finished / Stopped | when, and by whom if stopped | grey |
| full ◷ | Full (a machine) | "New work waits: *the reason*", and how many tasks wait there | grey |
| down ! | Not answering (a machine) | for how long | warm |

**The colour rule.** Only what needs you is warm (the page's `--needs-you`), and then its glyph is ● whatever its
state, so "your move" is one shape. What moves is blue (`--background`). What waits or is held is grey (`--idle`).
Merged is green. Nothing else is coloured: no purple, no orange for "working" (today's orange "working" reads as an
alarm). Tests: `WebApp/tests/glance.test.mjs` (every state reached and said in English and Spanish, warm exactly
when it needs you, no toned mark without its word).

**Today's values, mapped** (`taskNow`, `sessionNow`, `leadNow`, `machineNow`, `jobNow`):

| Today | Becomes |
| --- | --- |
| task `blocked` with `hold` (new) | **on hold**, by whom, why. Today the lead's set-aside is `blocked` with no reason: the owner's "Blocked, 3" |
| task `blocked` with `after` | **waiting** for "*task*" to merge first |
| task `blocked` with an open question card about it | **waiting for you**: the question |
| task `blocked`, nothing else | **blocked**, "and the lead hasn't said on what" (until the node sends why) |
| task `kept` | **on hold** by the lead, its `keptBecause` as why |
| task `planned` | **waiting**: queued, after whom |
| task `running` / `review` (state "Ready to merge") | **working** / **in review** / **ready** |
| task `failed`, `reverted` | **failed**, why, who decides |
| task `done`, `folded`; `abandoned` | **merged**; **ended** ("Dropped by the lead: why") |
| session `needs-you`; `working`, `background`; `idle`, `done`; paused; ended | waiting for you; working; idle; on hold by you; ended |
| lead turn `working`, `needsInput`, `apiError`, `usageLimit`, `idle` | working (its own line, else its tool call in words: "Running a helper agent: …", never "Allow: …"); waiting for you; failed (yours); waiting for the limit; idle |
| node `room.holds` load, sessions, memory, slots | machine **full**, the reason in words |
| gate job queued, running, done, over_budget, stopped, failed, lost | waiting for a slot; working ("Running on Hub for 34m of its 60m"); ended "Finished"; failed "Stopped at its time budget"; ended "Stopped by *who*"; failed, why; **failed and yours**: "PC lost track of it: its work so far is on its branch" |

## (b) The one-glance view

One screen per project and one for every machine. Read top to bottom it answers: is it working (the sentence), who
does what where (the lead line, the rows' "on Hub · for 34m"), at which stage (the flow line), and what waits on me
(the warm block, always first, absent when empty).

```
 Every machine   [example-shop]   example-docs
 example-shop
 3 tasks moving on 3 machines. 1 thing needs you. 3 tasks on hold.
┌───────────────────────────────────────────────────────────────────────────┐
│ ▶ Working   Lead                                         on Mac · for 4m  │
│             Planning the next batch after the survey  1 of its questions  │
│             needs you.                         [Open the lead's session]  │
└───────────────────────────────────────────────────────────────────────────┘
 1 queued → 3 in progress → 1 in review → 0 merging → 1 merged    3 set aside
┌ Needs you · 1 ────────────────────────────────────────────── (warm) ──────┐
│ ● Needs you  Rank search results by sales               on Mac · for 9m   │
│              Waiting for your answer: Rank by units sold, or by revenue?  │
└───────────────────────────────────────────────────────────────────────────┘
 Moving · 3
   ▶ Working    Checkout form validation                   on Mac · for 12m
                Adding an error message under each field
   ▶ Working    Resize product images on upload            on Hub · for 34m
                Running the image tests
   ◎ In review  Dark mode for the store front               on PC · for 3m
                A verifier checks its work
 Waiting · 1
   ◷ Waiting    Retry failed payment webhooks               on Mac · for 6m
                Waiting for a free slot on Mac: its load 53 is over its limit 48
 Set aside · 3
   ‖ On hold    Support old browsers · Export orders to PDF · Colour themes …
                On hold by the lead: The survey found few people would use
                these. Put aside until the checkout ships.   [Bring them back]
 Done today · 1
   ✓ Merged     Rate-limit the login form       Merged 50m ago
```

Every machine (`#/glance`): the same sentence over all projects ("3 tasks moving on 3 machines. 2 things need you."),
the warm block (here also "● Lost · Rebuild the docs search index · PC lost track of it"), then **one card per
machine**: its name and how it is reached ("this node", "through the gate"), its state ("◷ Full: New work waits: its
load 53 is over its limit 48. 1 task waits for a slot here."; "▶ Running 1 agent"), and each agent on it with its
project. Then the projects, each with its sentence and flow line.

The words for today's cases: the three set-aside tasks read **"On hold by the lead: <its reason>"**, grey, one row;
the header never says "Nothing needs you" while the lead has open questions (it carries "1 of its questions needs
you"); "Workers wait: load" becomes the machine's own line with the reason and the count; a tool label reads "Running a
helper agent: Read …"; a lead that spoke but has no records shows its last line, not "Nothing has passed"; and the hub
and the PC are cards beside this machine, their jobs as rows.

## (c) Three levels

1. **Glance**: the screens above. No click needed to know what is moving, waiting, held, and what is yours.
2. **Detail, one click**: a row opens in place (`?open=<task>`, so it can be linked): its goal, its line now, its last
   line verbatim (`$ npm test › 41 passing, 2 to go`), its gate job ("Running on Hub for 34m of its 60m"), who decides
   next, and **Terminal** and **Chat**. A lead's row opens the lead's own session.
3. **Intervene, from the detail**: the state's own action first and solid (Answer for a question, Accept for ready,
   Start it now / Bring them back for a hold, Restart for a lost job, Ask the lead why for a bare block, Check the
   machine for one not answering), then Message, Stop (while it moves), Restart. Each sends one request the node
   already knows where it can (`session.reply`, `tell`, `stop`); in the mock each says what it would do.

## (d) What the node must send that it does not today

1. **A hold, with who and why.** `update_task(status: "blocked")` takes a `reason` and drops it
   (`Sources/VibeCore/LeadToolset.swift:1917-1918`; allowed states `:1114`); there is no set-aside state. Add
   `hold { by, why, since }` to `LeadTask` (beside `keptBecause`, `Sources/VibeCore/LeadBoard.swift:964`) and send it
   in `BoardValue.task` (`Sources/VibeNode/Live/BoardValue.swift:112-147`, schema `WireSchema.swift:648`).
2. **Why a task is blocked, and what unblocks it.** `blocker` is set by a worker's report (`LeadToolset.swift:6759`),
   `stop_worker` (`:2773`) and over-budget (`:6901`), never by the lead's own block; send `blocker` from that `reason`
   and an `unblock { who, action }`. The forecast's "waits on something not said" (`LeadEstimates.swift:197-204`,
   `WebApp/js/forecast.js:46-53`) then goes away by itself.
3. **What a wait waits on.** A refused worker start is written only to `room-waits/<uuid>.json`
   (`Sources/VibeCore/LeadWitness.swift:1033-1050, 1093-1101`), read only to wake the lead (`RoomWatch.swift:104-108`);
   heavy-slot waiters name their task (`Sources/VibeCore/TestLock.swift:14, 429-450`) but the node never reads them.
   Send `wait { on: slot|task|tests|machine|limit, machine, since, detail }` on the task.
4. **True room words.** `room.holds: load` holds **merge tests** only (`LeadToolset.swift:5838-5875`); worker starts
   are refused on sessions and memory (`:5802-5803`). The page's "Workers wait: load" (`WebApp/js/i18n.js:41`) is
   wrong; `RoomWatch.value` (`Sources/VibeNode/Engine/RoomWatch.swift:116-147`) should also list which tasks wait.
5. **The lead's own line.** `turn.doing` is a tool label (`ToolActivity.describe`, `Sources/VibeCore/SessionOrdering.swift:95-128`,
   "Agent: …" at `:117`; `LeadStore.swift:96-112`) or, when asking, the prompt itself. Add a `says` the lead sets
   (a short status argument on `post_update` or `record_decision`) and send it on `LeadStore.Turn.value` (`:109-112`).
6. **Merging.** No "merging" is ever sent (the page looks for it, `WebApp/js/conversation.js:112`); the facts exist
   (`run/merge-started`, `Sources/VibeCore/LeadPipelineWatch.swift:84-98`; `Signals.merging` `:40-47`). Send
   `wait { on: "tests" }` while a task's merge tests run.
7. **A hold on the whole team.** Merge holds and a red main (`Sources/VibeCore/LeadPipeline.swift:84-104`,
   `LeadBoard.swift:1606`) reach only the lead. Send `hold { by, why, since }` on the lead value.
8. **The other machines.** Gate jobs live in `~/.vibeswitcher/remote/jobs/JOB/state` (`scripts/remote/remote-job:71-76`,
   states at `:123, :190, :219-223`; `scripts/remote/remote-gate` queued `:490`, stopped `:548-549`, lost derived in
   `job_state` `:193-216`); no Swift reads them. Send `machines: [{ name, via, reach, room, jobs: [{ task, project,
   state, since, budget, last, by, why }] }]` on the node value (a failed job carries only its exit code today).
9. **Why a worker's chat is empty.** The chat needs a hook-given `transcriptPath` (`Sources/VibeNode/Stores/NodeSessions.swift:430-437`,
   `ChatStore.swift:493-509`); without it the page waits on an empty chat (`WebApp/js/socket.js:443-447`). Send the
   reason; the page says "No chat for this agent: <why>. Its terminal shows its work."
10. **Questions without cards.** The header counts open cards (`WebApp/js/views/project.js:931`,
    `conversation.js:99-107`); a board question with no card (`Sources/VibeNode/Engine/Answers.swift:106-108`) and a
    worker's question to the lead (`BoardValue.swift:259-260`) are never counted. The lead value's `questions`
    (`WireSchema.swift:442`) should be counted too.

## (e) The first slice, by how much confusion it removes

1. **Held is not blocked.** Node: `hold` stored and sent (d1); page: on hold, grey, the reason once for the group.
   Tests: LeadToolsetTests (the reason kept), a `board` wire vector with `hold`, `glance.test.mjs`'s mapping.
2. **"Needs you" counts every question.** Page: the header and the warm block count the lead's `questions.open` and
   its cardless questions (d10). Test: a project with an open question and no card never says "Nothing needs you".
3. **Every wait names what it waits on.** Node: `wait` (d3) and true room words (d4); page: "Waiting for a free slot
   on Mac: its load 53 is over its limit 48". Tests: RoomWatch value lists the waiting task; the page's room words.
4. **The lead in plain words.** Page first: `doingWords` on the Lead view's line (no "Allow:"); node: `says` (d5).
   Test: a tool label never shows as a prompt (in `glance.test.mjs` already).
5. **Every machine on one screen.** Node: `machines` from the gate (d8); page: the glance's machine cards and the
   flow line. Tests: a scratch gate's state files → the node value; the page's card per machine.
6. **The lead's session and a worker's terminal one click away**, and an empty chat that says why (d9). Tests: the
   Lead view links the lead's session; a session with no transcript names the reason.
7. **The project's centre says what the lead said**: the conversation lists only board records
   (`conversation.js:59-78`) and filters updates out by default (`:89-92`), so "Nothing has passed between you and the
   lead yet" shows while the lead has spoken. Show its latest line instead. Test: a lead with statements and no
   records never shows the empty line.
