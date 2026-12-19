# VibeSwitcher 2: the page, redesigned around the lead (2026-11-23)

The design the user settled while prototyping on the real node's data on 2026-11-23. The prototype is the reference
for layout and behaviour: `~/projects/vibeswitcher-ui-concepts/real-data/quick2.py` (it writes one self-contained page
from a snapshot of the node; `quick.py` holds how each line is derived). Where this text and the prototype differ, this
text wins.

## Why

The page mirrored the Mac app: a list of every session, a chat with every tool call. On the real node that was ten
rows of mostly noise, and the home said "Nothing needs you" while two things did. The user's words:

- "When I'm looking at a specific project, I want to just be talking to the lead … telling me as little as possible so
  that I don't get noise … very clean messages between the leader and myself, and decisions that need to be taken or
  status updates."
- "A list of the projects and the settings, and just the ultra-high-level stuff on the left side, small. Then in the
  center, the lead of whatever project we have selected. On the right side, the detail on the project: the tasks that
  are ongoing and whatever stats we have … similar to what we have on the Mac application, maybe a little bit better
  organized."
- "Very confusing: sometimes the tree is on the right side or the left." "I don't like having to go back."
- "We need different high-level goals so that we can keep track of everything. At the moment there are only tasks."
- "We need a system to estimate the duration of the tasks … part of the conversation between the lead and the worker,
  and then see how well they're actually doing the estimation."
- "It needs to be completely fully accessible and doable, everything from the website." "For now trust the page
  completely."

## Goals

1. Opening the page says, before anything is read, whether something waits on the user and where.
2. One project at a time: the user and its lead, nothing else in the centre.
3. Everything the user can do is doable from the page.
4. A roadmap per project in goals, with dates that are measured against what happened.

Not goals: the Mac app's window (unchanged); a phone layout beyond "usable"; cost panels.

Anti-goals: anything that moves between columns; bordered cards with a coloured edge; long text shown by default; an
invented number or date presented as the lead's.

## The layout: three fixed columns

One header row across all three, one gutter, one section-title style. Nothing changes sides in any state.

**Left, small (about 220 px).** The projects, each with a ring of its tasks by state and one line (`2 need you`, `4 in
motion`, `quiet`). New project. At the bottom: Your own sessions, This node, Settings. A one-line summary under them
(`1 need you · 4 in motion`). The session list of the old page is gone from here: sessions outside a project live
under Your own sessions.

**Centre.** The selected project. A header saying what needs the user (`2 things need you`, red, or `Nothing needs
you`), a switch between **Lead** and **Roadmap**, and in Lead the noise dial. Under it the team strip (counts by state,
each with its colour).

- **Lead**: only what passes between the lead and the user, one line each, oldest first:
  - a decision the lead asked (the question itself as the line: the first sentence that asks, else the first sentence),
    with the user's answer under it as theirs; an answered one is drawn muted, only an open one in the asking colour;
  - a result (what landed);
  - with the dial at its widest, the lead's status updates.
  Hashes are shortened to eight characters, a line is cut at a word.
  The whole text of any line opens in a side sheet rendered from its markdown (bold, code, lists, tables). Never a
  "more" link in the flow.
  **What waits on the user** sits at the bottom, above the message box, under `N question(s) for you`: who asks and
  since when, whether it blocks, the question, each option a full-width row, "or answer in your own words", and one
  line on what answering does. Two cards about one matter are shown as one (the node says which cards belong together:
  a held config change and the lead's question about it).
  Answering in the page sends the answer; the question leaves, the answer joins the conversation with "take it back"
  while the lead hasn't read it.
- **The dial** has three levels, each with its count: *Waiting on me* (open questions only), *Decisions and results*
  (the default), *Everything* (status updates too). Changing it keeps the view at the newest line.
- **Roadmap**: below.

**Right (about 320 px), tabs.** *Team*: the lead's latest statement and its time; tasks in motion and blocked, each
with a five-step bar (queued, working, audit, ready to merge, merged) in its state's colour; the queued count. A task
opens **in place**, under itself: its latest note, its audit, why it is blocked and on whom it waits, since when, and a
link to the worker's chat. *Stats*: the project's scorecard. *Files*: the lead's files and the project's place.
The right column is hidden in the Roadmap view.

**Other screens** (in the centre, same columns): Your own sessions (sessions outside a project, with the session view
the page has today: chat, terminal, inspector), This node (health, build, plugins), Settings, a worker's chat.

*Note, 2026-11-25:* at the user's request (the left column's three places should have "better UX inside, two columns,
category and detail, with a search"), Your own sessions, This node and Settings each open as two columns inside the
centre, one shared component (`WebApp/js/views/twocol.js`, one set of CSS rules): a narrow list (the page's title and
its buttons at its head, a search box, the rows under their headings) and the chosen row's detail beside it, their
headers one row as the three columns' are. The right column stays hidden on these screens, as before. Settings lists
its sections (the node's, each project's, Terminal · this browser) with their counts, and a search keeps the sections
holding a match with the words marked; This node lists the page's groups (what needs you and the notices first) with a
count or a one-word state; Your own sessions lists the sessions (need you, working, idle or ended) and shows the
session view beside the list. A team's session (a lead's, a worker's chat) still shows alone, with no list. The choice
is in the address (`#/settings/node/<section>`, `#/settings/<project>/<section>`, `#/settings/terminal`,
`#/node/<group>`, `#/sessions/new`, `#/s/<session>`); the old addresses open their first section or group. `/`
focuses the search, Esc clears it, ↑ ↓ move in the list. Under 760 px the two fold to one: the list, or the detail with
a way back to it. Beside the list a session's inspector is a column only from 1500 px of window (a sheet under it), so
the chat is never squeezed. `#/sessions` shows the start form beside the list rather than opening a session itself:
opening one marks a finished turn seen.

State colours, one meaning each, used everywhere: asked of you; working; in review or audit; ready or merged; blocked;
queued. Scrollbars are thin, without buttons. Light and dark. The page's words follow the browser's language (English
and Spanish first; a string table, no library).

**Deep links.** The address says what is on screen and back/forward walk it:
`#/p/<project>/lead?show=asks|all&tab=stats|files&task=<slug>&sheet=<item>`, `#/p/<project>/roadmap?open=<goal>,…`,
`#/sessions`, `#/s/<session>`, `#/node`, `#/settings` (each with its chosen row since 2026-11-25: the note under
Other screens). The old `#/s/…`, `#/p/…` addresses keep working.

## Goals (new in the node)

A project's lead keeps three to five goals and every task belongs to one.

- A goal: an id, a title in plain words, one line on what "done" means, an order, `open` or `done`.
- The lead's tools gain: set the goals (add, rename, reorder, close), and a task's goal (at `plan_task` and later). A
  task with none is "unsorted" and the lead is reminded at its next step while any is.
- The board carries the goals and each task's goal; so do the wire and `vibeswitcher board`.
- Kept in the lead's records with the board (the lead's own data: no new trust).
- A lead that keeps no goals costs nothing: the roadmap falls back (below).

## Estimates (new in the node)

- **Given by the worker, to the lead**: when a worker starts (its first progress report) and at each later one it says
  a likely time to done and a worst case, in minutes (`report_progress` gains `likelyMin`, `worstMin`; the lead's
  brief to a worker asks for them). The lead may set or correct a task's estimate itself.
- **Recorded by the node**: for every task its estimates as given (each with its time), when it started, each state
  change, when it merged.
- **Scored**: per project, how actual time to merge compares with the first likely estimate, over the last 20 merged
  tasks (the median ratio, and how many landed within the worst case). The correction is that ratio.
- **Forecast**: a task's landing is its corrected remaining estimate; a queued task's is placed after what it waits on
  and by the number of workers the project runs; a goal's is its last task's. Each is shown as a likely time and a
  range (to the corrected worst case). A blocked task has no date and says on whom it waits.
- A project with fewer than five merged tasks with estimates says so and shows the uncorrected numbers.
- The Stats tab shows the score ("estimates here run 1.8× over; 70% land inside the worst case").

## The roadmap view

A time axis from a little before now to the last landing: now, the hours of today, each midnight.

- **With goals**: one row per goal: its bar from its first start to its landing, the likely range as a band, a mark
  where each of its tasks lands (a diamond at now for a blocked one), the date and range on the right. A goal opens in
  place to its tasks, one line each, joined to it by branch lines, each with its own bar and date.
- **Without goals**: the tasks in motion, the blocked ones, and the queue as one band ("12 more tasks, all by …"),
  which opens to its rows.
- Every date says it is an estimate and where it comes from (the worker's, corrected by this project's history).

## Acting from the page (a change to the user's-voice rule)

Decided by the user on 2026-11-23: "for now trust the page completely", after being told what it costs: any process
that reaches a paired page's token can then act as the user, a team's own session included (it could approve its own
merge). Recommended instead, and the planned next step: a passkey touch per acting request.

- A paired page on **this machine's loopback** may send every request the command line can: answer, approve (single
  and batch), config and base accept or keep, send, tell, reply, new, end, rename, pause, resume, reopen, lead start
  and stop, settings, plugin on and off and add and remove, push and decline, hooks install, switch, stop. Each is
  recorded in the vault as the user's action as today, marked as made from a page (which token, which origin).
- A page reached over the **tailnet** keeps today's rule (reads and drafts) until the user decides otherwise.
  *2026-11-25, the user's answers:* the phone's page moves to HTTPS through `tailscale serve`, and page input reaches
  every session with each device's own key checked per message ([the H1 plan](../../process/v2-h1-plan.md#what-h1-alone-doesnt-decide-the-users-decisions));
  the rule above stands until that is built.
- One setting, `web_acts`: `off` (today's rule), `on` (this decision). The user turns it on from a terminal once; the
  node says what it means when they do. Off by default on a new node.
- The confirmation step is one seam (`PageVoice`): today "none"; a passkey check slots in there without touching the
  kinds or the page.
- What a page shows before an acting click is what the command line shows before its code: the card whole, the batch
  listed, the command of a shell request in full.
- `status` and This node say the page can act and since when.
- One pairing serves every tab of that origin in that browser profile: the tabs pass its secret to each other in memory
  (a BroadcastChannel named by the origin's host and port), never through storage, never inside a frame, and a tab
  holding another pairing's token keeps its own.
- What that widens: any script that runs on the node's own origin could ask for the secret. Nothing else runs there:
  the page's content policy allows only its own scripts, it is never framed (`frame-ancestors 'none'`), and plugin
  pages are served on their own port, another origin.

As built (the node's side, after its security reviews):

- `web_acts` is a level, kept in the host's vault, never a file:
  - `off` is the default: pages read and draft.
  - `confirm` asks for a passkey at each act (see below). It can't be set until a passkey is registered.
  - `trust` lets each click act as you.

  Only a terminal raises the level. A page may lower it.
- A lowering stays lowered. Lowering `web_acts`, turning it off, revoking, or dropping a pairing counts on the node at
  once, before the vault answers. From then on no answer from the vault, a refresh's included, puts the higher state
  back: an answer can only lower the node's copy or leave it. Only a terminal's raise counts upward, and only once the
  vault has kept it. Terminals' `set web_acts` run one at a time, and the terminal hears "lowered" only once the vault
  has kept it.
  - **What this doesn't promise.** If the vault refuses a lowering or doesn't answer, the node stays lowered and the
    terminal is told the lowering is not saved. It holds only until the node restarts: the restarted node loads the
    vault's level, which may be the higher one. Run the command again to save it. A revoke or a dropped pairing that
    the vault didn't keep holds the same way, until a restart, but the terminal isn't told.
- A page is admitted only on a token the host's vault knows. A host restart therefore needs every page paired again.
- Pairing is confirmed in the terminal. The page that opens `vibeswitcher web`'s address shows three words. The
  terminal asks you to type the words your own page shows, then your code.
  - Only then does that page get its pairing secret, once, on its open connection. It keeps the secret in memory only.
  - A page that merely took the address first stays a reader. So does any page after a reload.
  - A confirmed pairing watches the hosted terminals at every level, and acts as the level allows. It lasts 12 hours
    at most.
  - Turning acting off, revoking, or the pairing running out ends it at the next request. Any terminal stream it has
    open closes too.
- On a card or a batch, the page sends what it drew. If the card has changed since then, the node refuses
  (`changed`). This is checked again once the confirmation is given.
- A page never accepts a held config change whose review floor or guard rails differ from the recorded ones. The same
  goes for a first accept, or a change whose snapshot isn't sealed by this host's vault. Those are the terminal's.
- Masking shields pages only. The node masks pairing codes (and `#pair=` addresses, plain or percent-encoded) in what
  it serves a page:
  - a terminal's bytes, matched on what the screen shows, so cursor moves, colours and line breaks don't hide a code;
  - a transcript's text.

  Transcripts on disk (`~/.claude`, `~/.codex`) are not masked, and neither is a terminal you read yourself. A process
  that reads them can still read an address there. That alone no longer gives it a page that watches or acts: the
  terminal's confirmation stands in the way.
- What the terminal-only list protects, and what it doesn't. It keeps an acting page's token from widening its own
  reach, or from lasting:
  - A page can't raise `web_acts`, pair another page, switch the node to other code, install the agents' hooks, add a
    plugin, or start the node.
  - It can't set the review floors, the working policy, the reviewers' models, the guard rails (but `max_workers`, a page's since 2026-11-29: the settings-in-page design), lead mail or a
    plugin's settings.
  - It can't accept a held config change that would change those.
  - An approve list from a page leaves out what a page may not approve.

  It does **not** keep an acting page from doing what you can do in a session's day. A page can:
  - accept a held config change that keeps the floor and rails as recorded, or a base move;
  - answer and approve the leads' cards, merges included;
  - edit the session presets;
  - send text into any session, and start and end sessions;
  - stop the node.

  So at `trust`, whatever holds a page's two secrets while it is open acts as you there. That is the cost the user
  accepted ("for now trust the page completely").
- `confirm`: one passkey touch per act.
  - **Where it works.** A passkey works at `http://localhost:PORT`, not at `http://127.0.0.1`: WebAuthn takes no IP
    address as its relying party. The page answers on both names. They are two origins to the browser, so a pairing
    belongs to the one it was made on. `vibeswitcher web` prints the localhost address at `confirm`, or with
    `--localhost`. At `confirm`, a page at 127.0.0.1 watches but doesn't act.
  - **Registration.** `vibeswitcher web --passkey` asks you to type the three words of the one page to register on.
    Each confirmed page shows its words on This node.
    - That page's tabs show "Add a passkey". The tab you click asks the node for the offer; one connection holds it.
    - Your device asks you (Windows Hello, a security key). The tab then shows the first 6 characters of the new key's
      id, read from its own browser's answer, never from the node.
    - The terminal shows no id. It asks you to type those 6 characters, then your code. Typed, not compared: a key
      another client slipped in can't be kept by a glance at a matching screen.
    - The offer stays open until you keep the key or it runs out (5 minutes). Another page or tab asking or answering,
      a second answer, or characters that aren't the received key's: the terminal says so, with `web --revoke`, and
      nothing is kept. (The second review's K1: a client holding the token and secret answered first with its own
      software key, and the offer closed before your tab could contest it.)
    - The vault keeps the public key and its count, at most 5 keys, one registration at a time.
    - `status` and This node list the keys, with when each was added and last used.
    - A key added in the last week is said there too.
    - `vibeswitcher web --passkey --forget ID` drops one.
  - **Each act.**
    - The page first asks a challenge. It is bound to exactly that request: its kind, action, arguments (`seen`
      included), the page's token, the relying party and the origin.
    - The page shows the line naming what is approved. Your device signs it with your PIN or biometric.
    - The node checks, before anything is recorded: the origin (`http://localhost:PORT`, not cross-origin), the relying
      party, presence and verification, the ES256 signature, the challenge (live, unused, for this request), and the
      count.
    - The act is recorded with the line, and the reply gives the line back.
  - **What it doesn't protect against.**
    - A process that drives the browser (the DevTools protocol, an extension, a compromised profile) can't act or
      replay without your touch. But it can change what the page shows and ask a challenge for another request. Your
      device's prompt doesn't name the request, so a touch proves you were there and meant to approve something, not
      what you read. The vault's record shows what was approved, so a mismatch can be seen afterwards; nothing stops
      it before.
    - The attestation is "none": the node makes no claim about the device that made a key (a software key in a
      browser profile passes as well as a security key). The page you named and your code are what vouch for it.
    - Registration and the level itself rest on the user's-voice rule. On a machine where that rule can be passed
      (WSL's interop: the second review's finding B), a process that passes as the terminal can register its own key
      or change the level. So `confirm` protects against a stolen token or a driven browser. It does not protect
      against a process that passes as your terminal.
    - On a machine where sessions can run Windows programs (WSL's interop), a process holding the token and secret
      can ask a challenge for its own request and call Windows' own WebAuthn API with the relying party "localhost"
      and client data it writes itself. Windows Hello then shows "localhost", not the action. So `confirm` buys "no
      silent acting", not "no acting": nothing acts without your touch, but a touch can approve what you didn't
      read. For approving, pushing, building and plugins the terminal stays the stronger voice (the second review's
      K2).

## Constraints

- The page stays plain HTML, CSS and JavaScript, embedded, no framework, no remote anything (its content policy).
- Text from agents is drawn inert, as today; the side sheet's markdown renderer builds DOM nodes, never HTML strings.
- Snapshots in parts, the chat window and typed kinds stay as they are; new fields go through `WireSchema`.
- Nothing under `Sources/VibeSwitcher`, `Tests/VibeSwitcherTests` or `Web/` is edited. The lead's tools live in
  `VibeCore`, shared with the Mac app: additions only, each with a port-map row.

## Approaches considered

1. **Rework the page in place, on today's wire, then add goals, estimates and acting** (chosen). The layout, the lead
   conversation, the dial, tabs, in-place tasks and deep links need nothing new from the node; they ship first and the
   user judges them on the real node. Goals, estimates and acting are each a node change with its own review.
2. **Build the node's side first.** The roadmap would be real from day one, but nothing would be visible for a week.
3. **A second page beside the old one.** Safer to switch back, but two pages to keep and the budget (1 MiB embed) is
   95% used.

## Build order

1. The page: three columns, the lead conversation and dial, the waiting block, tabs, tasks in place, the side sheet,
   deep links, the language table, the other screens moved under the left links. Roadmap in its without-goals form
   from data the board has (no dates yet). `PageCheckTests` and the real-node page check follow the new page.
2. Acting from the page (`web_acts`, `PageVoice`, the kinds, the record's mark), with an independent security review.
3. Goals (the lead's tools, the board, the wire, the roadmap's with-goals form).
4. Estimates (the report's fields, the record, the score, the forecast, the dates on the roadmap and Stats).

## Left to the builder

The exact markup and CSS (the prototype's are a starting point, not a requirement); how the page groups two cards
about one matter until the node says so (step 1 may leave them as two); the string table's shape; the forecast's code.

## The node you are on (2026-11-29)

The user, looking at the page: "the node stuff should be a lot more visible and clear throughout"; "when creating a
project how do i tell in which device?"; and of the left column's foot, "can i be connected with multiple nodes?". Soon
two tabs will show two nodes (a Linux server and a Mac). A page shows one node; nothing on it may leave a doubt which.

**One element, the node's identity** (`js/nodeid.js` reads it, `views/nodeid.js` draws it): a tile with the name's
first letter in one of six calm tints (picked from the name, so two nodes' tabs differ at a glance; the node mark when
there is no name), the machine's name, and under it its system and whether it answers now (a dot: connected,
reconnecting, not answering, not paired). The same element at three sizes: the frame's (`head`), a narrow screen's strip
(`strip`) and an inline tag (`tag`, "New project on [d] devbox"). The fleet view grows from it: the head becomes the
switcher listing every node as this element, and each item there carries the tag; nothing here is replaced.

- **Desktop (over 900 px)**: it is the left column's head, where "VibeSwitcher" stood (the brand stays in the tab's
  title): the name the largest words of the column, a link to This node, with This node's notices beside it ("1
  notice", the asking colour when something there needs you). The foot's "This node" row goes: two links to one place
  read as two places.
- **Narrow (900 px and under, the left column a drawer)**: the same head in the drawer, and a strip of its own at the
  top of every screen, over the screen's header: tile, name, system, the dot and its word; a tap opens This node.
- **The tab's title** starts with the name: `devbox — (2) example-site · VibeSwitcher` (the count after the name, so
  the tab bar's first letters differ between two nodes). Without a name: the address the page came from.
- **The foot**, grouped so no row needs a tooltip: the places (Your own sessions, Settings); "Everything on devbox"
  (what needs you across the node, its count a link to the next place that waits; what moves; Brief me); "This page"
  (whether it acts for you on devbox, with Turn off, whose title says what it does: acting off for every page on
  devbox, which go back to reading and drafting). Words and grouping only; the acting row's code path is as it was.
- **Every start surface names the node**: New project and Start a lead ("New project on devbox"), New session ("New
  session on devbox"), Resume (its title, "Resume on devbox"), the folder fields' labels ("Folder on devbox"), and the
  button's confirmation and the node's refusal repeat it ("Made … on devbox", "devbox refused it: …").
- **This node** leads with the identity before health: name, system, the address the page is served from, the build;
  and once, quietly: "A page shows one node. Another node opens in its own tab, from that node's own address."
- **Older node** (no name on the wire): "This node" and the address ("This node · 127.0.0.1:8765"), and This node says
  its build doesn't send a name.

**What an unpaired page may show, and why.** Before pairing the page has no token: the socket gives it nothing, its
name included, and that stays so (no new field before auth, no new request kind). What it knows without the node: the
address it was opened from (`location.host`, which the user typed or was given; on a tailnet often the machine's name
itself). So the not-paired page and its frame name that address: "Pair this page with the node at 127.0.0.1:8765", the
pairing line to run "in a terminal on that machine", and the one-node-a-tab line. It also says, marked as this
browser's memory, the name this browser last saw at this address while paired ("Last paired here: devbox, Linux"),
kept in this origin's own storage (`vs.node`, beside `vs.frame`, the shape the skeletons keep) when a paired page
showed it. That is nothing the node tells an unpaired page; a browser that never paired here shows the address only.

**The wire.** The `node` value gets one additive field, `machine: { name, system }`: the name from the node's own host
name (`gethostname`, a trailing `.local` dropped), made inert as the node's other shown strings (`ConfigSeal.inert`) and
cut at 64 characters; `system` is `linux` or `macos`. The page treats it as text (never markup), cuts it again, and
elides it in the layout with the whole name on hover. The hello is unchanged.

## The network (2026-11-29)

The user, after a day with a node on their Linux server, the page on their Mac through an ssh tunnel and a phone:
"I don't understand why we don't have a page that is the representation of the network, with the different nodes and
the capabilities each has, to understand what is happening. Right now I'm a bit confused about what is running where
and what I can do." Earlier: "can i be connected with multiple nodes?", and of a build on the server: "Are you building
this, or is it being built by somebody else, or that's on the server?".

**One page, Network** (`#/network`), that answers without a terminal: where am I, which nodes, what each can do, what
runs where, what I can do from here. Read-only facts and the actions the page already has; nothing on it gives a page
a power it hasn't got. Built with the page's design system as it is (`js/kit.js`'s components, style.css's tokens,
held by `tests/design.test.mjs` and `tests/components.test.mjs`): section titles, facts lists, the node tile, status
dots, buttons. No new colour, no new component kind.

**Where it is.** Its own place in the left column's foot, first: **Network**, then Your own sessions, Settings. The node
element (`views/nodeid.js`: the left column's head, the narrow strip, the tag) links to it, not to This node: the chip
is "the node", and the page about the node in the network is this one. This node stays as it is (health, notices,
logs, settings of the node) and is reached from Network's own buttons and from the head's notice count, which keeps
linking to `#/node/notices`. The tab's title: `devbox — Network · VibeSwitcher`.

### Layout

**Desktop (over 900 px).** The left column as on every screen; the centre is the page; the right column is hidden (as
on This node and Settings). One scrolling column of sections, at most 1080 px wide, its header the screen header's row:
"Network", and under it one line: "This browser talks to one node: devbox." Five sections, each a section title:

1. **Where you are.** A picture in boxes and one line, left to right: *This browser* (its system as the browser says:
   "Mac · Chrome") — the way (the line's label: "SSH tunnel or this machine", "Tailnet") — *devbox* (the node tile,
   name, "Linux · Connected"). Under it a facts list: Address (`127.0.0.1:18791`), How (the way in a sentence, below),
   Build ("running since Nov 29, 7:57 AM f62aef6", `buildWords`), This tab ("Reads and drafts" | "Acts for you", with
   the acting row's Turn off where it acts), Until (the pairing's end: "Dec 6, 7:57 AM"; "not known" on a node that
   doesn't send it).
2. **Nodes (1).** A grid of cards, 320 px each. Today one card, the node this page talks to, and beside it one dashed
   frame that is not a card: "Only one node here. Another node opens in its own tab, from its own address. Linking
   nodes so one page shows them all comes later." No fake list, no empty card with a name. The card: the tile, name,
   "Linux · Connected"; Load ("53.2 · 5-minute average · limit 48", `roomWords`), Memory (the room's: "Pressure and
   swap-out not read on Linux"); Running ("1 lead, 3 workers, 2 of your own · 2 projects"); Needs you ("4 things",
   the asking colour, a link to the first place that waits; "Nothing" when calm). Its foot: "This node" (a link to
   `#/node`).
3. **What devbox can do.** One block per node, a facts list in plain words, each row a fact the node knows or "not
   known":
   - *Claude Code*: "Installed · 2.1.328 · signed in (a…@g…com)"; installed but no version: "Installed · version not
     known"; signed in not known: "sign-in not known"; missing: "Not installed: new leads and workers can't start".
   - *Codex*: "Installed · version not known · sign-in not known", or "Not installed (only your own sessions use it)".
   - *git*: "Installed" | "Not installed: leads can't start".
   - *Plugins on*: their titles ("Shell, Wallet"), or "None".
   - *Projects*: the projects with a lead here, by name ("example-site, api"); and the rule as the node has it: "The
     node keeps no list of allowed folders: a project starts in any folder you choose on devbox."
   - *Builds for*: "not known: the node doesn't say which systems it can build for."
   - *Errands for other nodes*: "Not yet: this build has no errands." Then the errands design's capabilities, each one
     line, muted, "not yet": a clean browser, your own browser (logged in), this machine's system and tools for
     another node, an Android phone plugged in, your Android phone's screen, your desktop screen ("reserved").
4. **What runs where.** Grouped by node (its tile and name as the group's head, one today), then by project (the
   project's name, a link to its lead view), then "Your own sessions". Each session one row: its role as a word
   (Lead, Worker, Verifier, Yours), its title (name, task, else folder), its agent (Claude, Codex, Shell), its state
   as a dot and word (Needs you, Working, Idle, Done…) and since when; the row is a link to the session (`#/s/<id>`)
   or, for the lead, to the project. Empty: "Nothing runs on devbox now."
5. **From here.** Four buttons, never a command: **New project on devbox** (`#/new`), **New session on devbox**
   (`#/sessions/new`), **devbox's notices** (`#/node/notices`, with the count), **Pair another browser** (see the
   decision below). Buttons the page can't use now (a page that only reads: no New project) are drawn as they are
   elsewhere (their screen says why), never hidden silently.

**Narrow (900 px and under).** The left column is the drawer and the node strip heads the screen, as on every screen.
The sections in the same order, full width, 16 px gutters: the picture stacks (browser, the way, the node, top to
bottom); the cards one under the other, the dashed frame after them; a session row wraps to two lines (role and title;
agent, state and since); the buttons full width, one under the other.

### The words (English · Spanish)

| Key | English | Spanish |
| --- | --- | --- |
| title | Network | Red |
| lede | This browser talks to one node: {node}. | Este navegador habla con un nodo: {node}. |
| whereTitle | Where you are | Dónde estás |
| thisBrowser | This browser | Este navegador |
| wayLoopback | SSH tunnel or this machine | Túnel SSH o esta máquina |
| wayTunnel | SSH tunnel or forward | Túnel SSH o reenvío |
| wayTailnet | Tailnet | Tailnet |
| howLoopback | Through this computer's loopback address: the node on this machine, or a tunnel to it from another (not known which). | Por la dirección local de este ordenador: el nodo en esta máquina, o un túnel hasta él desde otra (no se sabe cuál). |
| howTunnel | Through a tunnel or a forward: the page's port ({here}) isn't the node's ({there}). | Por un túnel o un reenvío: el puerto de la página ({here}) no es el del nodo ({there}). |
| howTailnet | Over your tailnet, at the node's name there: reads and drafts only. | Por tu tailnet, con el nombre del nodo allí: solo lee y redacta. |
| howOther | Through {host}: not known how. | Por {host}: no se sabe cómo. |
| tabReads / tabActs | Reads and drafts · Acts for you | Lee y redacta · Actúa por ti |
| until | Until | Hasta |
| notKnown | not known | no se sabe |
| nodesTitle | Nodes ({n}) | Nodos ({n}) |
| onlyOne | Only one node here. Another node opens in its own tab, from its own address. Linking nodes so one page shows them all comes later. | Solo hay un nodo aquí. Otro nodo se abre en su propia pestaña, desde su propia dirección. Enlazar nodos para verlos todos en una página llegará más adelante. |
| running | {leads} · {workers} · {own} · {projects} | {leads} · {workers} · {own} · {projects} |
| needsYou / nothing | {n} things need you · Nothing needs you | {n} cosas te necesitan · Nada te necesita |
| canTitle | What {node} can do | Qué puede hacer {node} |
| installed / notInstalled | Installed · Not installed | Instalado · No instalado |
| signedIn | signed in ({account}) | con sesión iniciada ({account}) |
| versionUnknown / signInUnknown | version not known · sign-in not known | versión: no se sabe · sesión: no se sabe |
| noClaude | Not installed: new leads and workers can't start | No instalado: no pueden empezar leads ni workers nuevos |
| noGit | Not installed: leads can't start | No instalado: los leads no pueden empezar |
| plugins / noPlugins | Plugins on · None | Plugins activados · Ninguno |
| projectsRule | The node keeps no list of allowed folders: a project starts in any folder you choose on {node}. | El nodo no guarda una lista de carpetas permitidas: un proyecto empieza en la carpeta que elijas en {node}. |
| buildsFor | not known: the node doesn't say which systems it can build for. | no se sabe: el nodo no dice para qué sistemas puede compilar. |
| errands | Not yet: this build has no errands. | Aún no: esta versión no tiene encargos. |
| runsTitle | What runs where | Qué se ejecuta dónde |
| roles | Lead · Worker · Verifier · Yours | Lead · Worker · Verificador · Tuya |
| nothingRuns | Nothing runs on {node} now. | Ahora no se ejecuta nada en {node}. |
| hereTitle | From here | Desde aquí |
| newProject / newSession | New project on {node} · New session on {node} | Nuevo proyecto en {node} · Nueva sesión en {node} |
| notices | {node}'s notices | Avisos de {node} |
| pair | Pair another browser | Emparejar otro navegador |

The state words, durations, role and agent names are the page's own (`js/words.js`, the inspector's), not new.

### Where each fact comes from

| Fact | From | Unknown |
| --- | --- | --- |
| The node's name, system, whether it answers | `node.machine`, the connection (`js/nodeid.js`'s `identity`) | the address, "This node" (as today) |
| Build, since when | `node.server.commit`, `node.server.startedAt` | the row is left out (as on This node) |
| Address | `location.host` | — |
| How the page reaches it | the page itself: `location.hostname` is loopback (`127.0.0.1`, `localhost`, `::1`), or a MagicDNS name (`*.ts.net`: the tailnet's listener takes only its own name as Host); the port compared with `node.web.port` | loopback on the node's port: "not known which" (the node can't tell a tunnel from this machine either: both reach it on loopback) |
| This tab reads or acts | `hello.auth.rights` (`store.acts()`) | — |
| Until | `hello.auth.expiresAt`: **on the wire, dropped by the page today**; the store keeps it (a page change, no wire change) | "not known" |
| This browser's system | `navigator.userAgentData.platform`, else the user agent's | "This browser" alone |
| Load, memory, team counts | `node.room` (`roomWords`) | the room's own "not read on Linux"; no room: "not known" |
| Sessions, roles, states | `sessions`: `role`, `agent`, `shownStatus`, `since`, `name`/`task`/`project`, the session id's node part (`local:` today) | — |
| Which project a worker or verifier is in | the session's `lead` (its board's project id, from the folder the host started it in): **on the wire, dropped for every role but lead by `wire.session`**; kept as `team` (a page change) | a team session whose project the node doesn't say: a group of its own, "Project not known", never under Your own sessions |
| Projects | `leads` and `boards` (`projectsOf`) | — |
| Needs you | `waitingPlaces` | — |
| Plugins on | `node.plugins` (as `hello.plugins`) | "not known" on a node before plugins |
| Claude signed in | `node.usage.account` (the account `~/.claude.json` names, masked by the node; no credential read) | "sign-in not known" before the first usage read, or with none |
| Claude Code, Codex installed; Claude's version; git installed | **missing on the wire**: W1 | "not known" on a node that doesn't send it |
| Codex's version, Codex signed in | not known to the node (nothing reads them without running Codex or reading its files) | "not known", always, in this slice |
| Builds for which systems | not known to the node | "not known", always |
| Errands capabilities | the errands design (branch `v2-errands-design`); no errand code in this build | "not yet", each |
| Allowed projects | the node keeps no allow-list: `folder.list` lists the home's folders but hidden and sealed ones (`FolderLister`) | — |

**The wire addition, one, additive (W1).** The `node` value gets an optional `tools`: `{ agents: [{ agent: "claude" |
"codex", found: bool, version: string? }], git: bool }`, made where `status` is made, from what the node already looks
at, **nothing run**: Claude from its link (`NodePreflight.claudeLink`, `resolve`: realpath and a stat), its version the
last part of the resolved path when it is `…/claude/versions/<version>` (the native install, `VersionedClaude`), else
null; Codex from its link (`NodePreflight.codexLink`), version null; git from `Platform.Tools.git` not being
`absentGit`. A version is inert and cut at 32 characters. `WireSchema` gains `node.tools` and `node.tools.agent`
(optional fields; the vectors regenerated); the hello is unchanged; no new kind.

### A second node, later

Nothing here assumes one node. The page reads "the nodes this page knows" as a list of one (`[{ id: 'local', machine,
room, tools, plugins, … }]`) and draws a card, a capabilities block and a group in What runs where for each; a session
falls in its node's group by its id's node part (`NodeIds.node`, `local` until nodes have names). When the errands
link lands, its `offers` stream (each peer's name, capabilities and facts, the kinds granted or asked) gives each other
node a card and a capabilities block from the same code, its sessions their group, and the dashed frame becomes "Link
another node" (the link's own flow). The first section stays about this browser and the node it talks to.

### What the lead settled, and what changed in the build (2026-11-29)

- *Pair another browser…* stays, opening This node's Web page (`#/node/web`): no new power. The node chip in every
  header links to Network; This node is reached from Network's buttons and its card's link (the chip's notice count is
  words inside that one link: a link can't hold another).
- `node.tools` as above, and two more additive fields the lead asked for: the room's `memoryFree` and `memoryTotal`
  (bytes; `/proc/meminfo`'s MemAvailable and MemTotal in the same reading the load comes from), shown as "12.4 GB free
  of 31.2 GB" on the card and This node; left out by a node that doesn't read them, whose old words stay.
- Under Where you are, one sentence, always: "A node is a machine running VibeSwitcher's node. This browser's machine
  is not one unless a node runs on it too: the work shown here runs on devbox, not on this computer."
- How: a loopback address on the node's port from a browser on another system than the node's ("this browser is on Mac
  and the node on Linux") is a tunnel too, said with that reason; on the same system it stays "not known which".
- This tab: the acting line with Turn off, and beside it "This page can read devbox until …" (`hello.auth.expiresAt`
  is the token's end: 24 hours on loopback, 8 on the tailnet), and while it acts "How long it acts: not known (a
  pairing lasts 12 hours at most)": acting's own end (`ActingPages.life`, from the pairing's confirmation) isn't on the
  wire, so the lead's "acts until …" is said as these two facts rather than a date that would be the token's.
- What runs where: every row, the lead's too, is a link to that session; a lead's row has a slot for its `turn` line
  (the first-project branch adds `turn`; this base has none, so the slot is empty and hidden).
- The "Only one node here" frame adds what a second node would bring: "Linking nodes, so a lead on one machine can ask
  another for something only it has, comes later."

### Decisions for the lead (asked with the mock)

1. **Pair another browser.** Pairing is `web.open`, terminal-only by the node's rule ("a page would widen its own
   reach"). A page may not pair, and this page adds no power. Proposed: the button opens This node's Web page group
   (`#/node/web`), which says how pairing works there. The other choice is to leave the action out.
2. **The node chip** goes to Network, not This node (This node from the page's buttons and the notice count).
3. **W1** as above, and "SSH tunnel or this machine: not known which" for a loopback address on the node's port.

## A first project on a fresh node (2026-11-29)

After the first day on the Linux server ("I really want the system to be as proactive and as self-sufficient as
possible"), the page says what a fresh node needs and what its lead is doing, and gives no page a new power: what a page
may do on a first project returns with the passkey confirmation. The security side, and the table of what is tightened,
is the security document's [S13](2026-11-13-v2-security-architecture.md#s13-a-first-project-on-a-fresh-node-what-the-page-shows-2026-11-29).

- **The lead's line**, under the team strip and atop the team column: *working* with a pulsing dot and what it does,
  *waits on an answer*, or *stopped* with the cause in plain words (a failed turn: "the lead reported a sign-in error on
  devbox: if Claude Code isn't signed in there, sign in…"; the error itself on hover). The left column says the same
  before anything else moves, and a lead at work with no task in motion counts as moving.
- **A start's needs**: a folder in no repository, or off the project allow-list, answers with its words and one command
  to copy, the real folder in it (`vibeswitcher lead ~/projects/x --init --allow`); nothing is made from the page.
- **A first look**: its cards (the project's config, the home's, the base's first head) appear on the project's page,
  each with its terminal command and Copy; the start says what waits, the page first, the commands last.
- **The held card says what it shows**: each item "shown whole below", "N changed lines shown of M" or "not shown here";
  beside Accept, "3 of 5 held things can't be shown whole on this page" and "accepting here accepts all of it, shown or
  not" with `vibeswitcher config held FOLDER --long` (the user's decision, 2026-11-29: keep the click, make the card
  honest).
- **After a restart**: every item and rule listed; a rule's value from the unsealed snapshot reads "(was X at your last
  accept, per a snapshot nothing vouches for)"; an item that can't be read now, "Can't be read now" or "Not there now".
  Projects whose lead the restart ended stay listed, with Resume and Start fresh.
- Smaller: `~` in every folder field (F1); the Goal box a paragraph tall (F4); "Start it again here" above buttons that do
  (F6); an open tab takes a new `#pair=` address (F24); sessions in a terminal the node didn't start counted apart (F12);
  a question's line keeps `.tools/` (F13).
