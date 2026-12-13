# Review 10 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` from a clean checkout of commit `f5cba33` (no footage, no renders, no
labels, no model weights). Request: `2026-12-08-review-10-request.md`. Response, with the package's
absolute paths replaced by `<package>/` and otherwise unedited: `2026-12-08-review-10-astra-response.md`.

Triage by the project's technical owner, the same day. "Verified" means I reproduced the finding from the
code or wrote a check that fails on the code as reviewed; "accepted on reading" means I agree and have not
reproduced it; "declined" comes with the argument. Ledger R-10 carries the corrections to earlier entries.
Fixes: engine, reader, Mac pointer, scene view, network, camera and packager `0e94be8`, with a follow-up
`2e4eea7`; head camera, Board, Paint, sound and instrument (their authors) `f0f16b2`; menu and particles (their
author) `ad9ceb2`; water (its author) `cdf4f54`.

**These fixes have not been independently reviewed.** No review 11 was requested. The reviewer's own
answer to "what evidence next" (section E) is that for two of the three places that have been blockers four
reviews running, more reading does not help: the desktop button needs the Mac, and the pinch rule needs the
phone and labelled hands. Sending the same kind of package a fifth time would produce a fifth list of
orderings in code that has never met the thing it controls. What was built instead is what those sessions
need (an observation log for the button, below) and the software orderings the reviewer could name.

## Verdict taken from the review

Five blockers, fourteen majors, two minors. Review 09's four blockers: one closed for the sequence reported
(missing evidence before a pinch begins), one closed for the reported geometry and open in general (a
newcomer inheriting a hold), two open (the desktop button; the fence around a change of owner). All five of
this review's blockers are in the same three places as before: whose press the Mac's button is; what a pinch
is allowed to do across a change of owner; which identity a hand continues.

The answer on a first session is unchanged for the fourth review running: the demos, yes, supervised, with
desktop control off and external MIDI disconnected; the Mac pointer moving without clicks, conditionally
(first show that a slow physical takeover and Escape stop it, also at a display edge); clicking, no.
Nothing in this document changes that. None of it has been tried on the real desktop, with a camera, with a
live hand or with a second sender.

## Where the review showed the author wrong

| What I wrote or built | What is true |
|---|---|
| Triage 09, finding 1: "an up stays unconfirmed until the system is read back as up" | The first read that said "up" settled it, and a press still on its way also reads "up": the press then applied, the up was lost, nothing was owed. The repeat could be posted under a physical press held since before the up. And nothing stopped the pointer moving, or a second press, while the first release was unsettled |
| `routing.anUpThatWentThroughIsNotRepeatedOverSomebodyElsesPress` as evidence | It compared a real uptime with the stand-in's clock that starts at zero, so the injected press was "after the release" whenever it was injected. It passed for a reason that was not the rule |
| Triage 09, finding 6, and `InputTracker.dropGestures`: "a pinch that begins after the change is the new consumer's" | "Begins" was the arrival of the packet that announced it, a dwell and a packet's age after the fingers closed: a shallow pinch closed 12 ms before clicks were switched on clicked. And a packet stamped before the change could be handed over after the read that followed it |
| Triage 09, finding 3: the fence lasts "until the hand has been SEEN open" | It was forgotten whenever the reader showed no pointer for the hand, which one packet without it could cause; "open" was not asked of fingertips in view; a relaxed hand is never "open", so a click that was complete before the change fenced its hand indefinitely; and the fenced hand's palm still opened the menu |
| `8f5cbf2`, finding 4's rewrite of the matcher | Ending a hold that two hands in sight could both be skipped the question for the other hand, which then kept another hold it could not be said to own (three identities). Ties under the cost ceiling went to whichever identity was listed first. An "exchange" was declared from two different assignments, neither of them the exchange |
| The engine's own comment since `8f5cbf2` (R-9 has it as "the blind deadline is resolved before an identity is given up"): "of the two deadlines a held pinch can have passed on this packet, the earlier one says how it ends" | The code asked the blind deadline first whenever both had passed: a hand lost at 0 with its fingers in view ended as a throw on a packet at 0.11 s and as an ending nobody saw on a packet at 0.31 s |
| Triage 09, finding 17: a hand that left "says when the ENGINE last saw it" | It said so under the pose the READER had last drawn, six packets older. A time on a pose that was not observed at that time |
| Triage 09, finding 15: "the AppKit draw entry asks what the frame clock asks" | The clock's own entry did not ask; and an attempt that drew nothing used the fire up |
| `sceneView.aViewWithoutSizeKeepsNothing` | Failed once in eight runs while another process loaded the GPU: with two frames in flight, the "no size" case was never reached and the view kept a drawable. Found verifying this round; the order is fixed and the check waits for the GPU |
| `input.aPinchBegunAfterTheChangeIsTheNewConsumers` | Its "A" was looked for on the wrong side of a mirrored canvas and could be B; "quiet" passed if A was not there at all |

## Findings

**1. Blocker — an up settled before its down applied; an up repeated under a physical press.** Accepted
on reading; the sequences are in new checks on a stand-in desktop that applies button events late
(`routing.anUpIsNotSettledBeforeItsDownWasSeen`, `…aButtonNobodyCanAccountForStopsHandControl`,
`…noUpRepeatedUnderAPressNobodyReported`). Not run against the class as reviewed (it does not compile
against the stand-in they need). Every press is now on record until its release is settled
(`SystemPointer.Press`): what was posted, when the press was first seen applied (the button read down, or
its event came back tagged), whether the up came back, whether somebody else's button-down was seen. A
release is settled by "up" only once the press is known to have been applied, or after a wait. A button
still down after the release is released again only on evidence that it is this app's own: monitors
running, their having seen this app's events come back, no foreign press seen, the up not come back.
Somebody else's press seen: theirs, hand control stops. No evidence either way: nothing is posted blind,
hand control stops and says the button may be stuck. The mouse monitors now stay until a press is settled.
**Not done, and not possible here:** all of it rests on how the real system behaves (how late it applies a
posted event, whether the tag survives, in what order monitors hear). Stated limit: without monitors that
see the app's own events, a press is taken as applied 0.1 s after its release was posted with the button
reading up.

**2. Blocker — moving and pressing while a release is unresolved.** Accepted on reading; in
`routing.nothingIsPostedWhileAReleaseIsNotSettled` (two clicks 25 ms apart on the late desktop: no move and
no press between a release and its settling; the second press waits 16 ms and is made; on a desktop 250 ms
late it is dropped, not merged). While a press is on record nothing else is posted. A press asked for
meanwhile waits up to 0.1 s. Successful and refused posts are counted apart; unresolved ownership is a
stopped state with its own words.

**3. Blocker — a pinch begun for one owner could click for the next.** Verified
(`input.aPinchIsTheirsWhoHadThePinchesWhenTheFingersClosed`, three arms; run against the reader as
reviewed: see the table at the end). Every event carries how long before its packet the hand did it; a
pinch belongs to whoever had the pinches when the fingers closed; that is asked of every begin on every
read, so a packet handed over late changes nothing; the pipeline reads the arrival time with its lock held;
and the change is dated when the pointer switched itself off, not when the next frame noticed.

**4. Blocker — one missing detection removed the fence.** Verified
(`input.theFenceDoesNotDependOnTheHandBeingShown`, both routes; `testAHandWhosePinchEndedOnItsLastPacketIsStillAHandTheEngineFollows`
fails on the engine as reviewed). The engine reports an identity it still follows also when the last thing
it saw of it was an ending. The fence ends on what was seen (a neutral pose after the change, a pinch of
the hand's own, the old pinch found to have been whole, the identity given up), never on the reader having
shown no pointer. **Residual:** an identity the engine gives up after 0.1 s unseen takes its fence with it;
the same hand returning as a new identity, still a fist, is not fenced.

**5. Blocker — with three identities, ending one doubtful hold let the other hand keep another.**
Verified (`testEndingOneDoubtfulHoldDoesNotLetTheOtherHandKeepAnother`, the reviewer's geometry in both
packet orders, fails on the engine as reviewed: one serial ended, the other kept). Every hold is now
settled from the plausible assignments before any identity is touched. Two more things came out of doing
that. A hand that could as well be the identity the OTHER hand was given ends its hold too (giving it to
nobody for a packet settled nothing: the other hand took its identity on that packet and the next one
found only one left). And two identities doubted together end together when one of them is given up
(`testAHandThatCouldBeAnIdentityOutOfSightIsNobodysAlsoWhenTheOtherHandsHoldEnds`: last seen on different
packets, the one left became the only fit and took the hand, pinch and all).

**6. Major — clipped winner, unclipped ambiguity.** Verified
(`testOfTwoIdentitiesPastTheCeilingTheNearerOneIsTakenWhicheverIsListedFirst`,
`testTwoHandsAreNotExchangedUnlessTheExchangeItselfFits`; both fail on the engine as reviewed). Ties under
the ceiling are broken by the real cost; an exchange is declared only when the exchange itself is among
the plausible assignments. **Not changed:** the ceiling itself. A plausible alternative can still really
cost less than the assignment chosen; that is by design (a known hand is never made a new one by the
stopping penalty) and it makes the engine err towards doubt, not towards a guess.

**7. Major — the fence disabled a hand indefinitely and let it operate the menu.** Verified
(`input.theFenceIsForWhatWasHeldAcrossTheChange`, four arms; `menu.fencedHand` by its author, seen failing
without the fix). The fence is put up for what was held across the change: a pinch, a fist, fingers nobody
could see after an old pinch. A click that was whole before the change fences nothing. It ends on a neutral
pose seen on ANY packet after the change (the pipeline keeps the time of the last one per identity), with
fingertips in view. A fenced hand's palm is not up for anybody, and `Pointer.fenced` is carried to
consumers: the menu refuses such a hand as owner and performs nothing for it. The engine's two-hand gesture
is withheld only when a fenced hand is one of its two.

**8. Major — a time on a pose not observed at that time.** Verified
(`input.aPointersTimeIsThatOfThePoseItShows`). A hand not on the newest packet stays exactly as drawn if
what was drawn is the engine's last observation; otherwise it is built from what the engine keeps. A
release reported late carries its own observation's time. `HandState.observedAt` is optional.

**9. Major — a turn-back confirmation revived after the gap that undid it.** Accepted on reading; fixed by
its author. Everything a turn has gathered is cleared when continuity breaks; the frozen-confirmation
check now runs through the thaw with the palm still down.

**10. Major — the blind deadline given priority.** Verified
(`testTheDeadlineThatPassedFirstSaysHowAHoldEndsHoweverLateThePacketThatFindsIt` fails on the engine as
reviewed for the packet at 0.31 s). The two deadlines are compared as times; the consumer's own timeout
ends holds by the same rule (`cancelAll(after:)`,
`testASilentSourceEndsAHoldTheWayAPacketThatLateWouldHave`).

**11. Major — a quick click's release older than its commit said.** Verified
(`input.aQuickClicksCommitIsAsOldAsItsRelease`: 20.8 ms of backdating now counted). `HandEvent.edgeAge`;
`Pointer.endedAge`; a commit that comes with the release is as old as the release, and the desktop's 0.3 s
limit is asked of that. **Not done:** which of the three moments a doubt's end is dated to is the engine's
and unchanged; the one stored example (70.87 ms in take `air-v1-a`) is of that kind.

**12. Major — Particles dated effects from the wrong clock.** Accepted; fixed by its author on
`Pointer.endedAge`: one age decision for the GPU burst, the CPU fallback, the flash and the sound, each
seen failing without it.

**13. Major — freshness of the next instrument frame is not motion through a gap.** Accepted; fixed by its
author, each bug put back and its checks seen to fail. A gap is judged on the hand's own sample clock as
well as the display's; the first fresh frame after one starts from the new pose; queued MIDI renewals take
effect at their own dates (the reviewer's two-renewal case). **Not done (author):** a note asked before a
gap and still in flight is not cancelled at the gap.

**14. Major — two draw entries, no shared rule.** Verified (`sceneView.oneFramePerFireWhoeverAsks`). One
way in, `drawFrame(fire:)`, for the frame clock and for AppKit; a fire is used up only by a frame that went
to the GPU; a drawable must be the view's own layer's; a note about a request is dropped if the request was
given up meanwhile. **Not done:** every case still runs on views in no window.

**15. Major — an output restart split one audio callback.** Accepted; fixed by its author with a
deterministic barrier between the epoch read and the commands (`sound.restartMidCallback`), seen failing
with the bug put back.

**16. Major — an early hand-camera failure left the head in shared mode.** Accepted. Core half: every
failed start ends through `stop`, and the head is told who holds the device (`CameraSource.holdsDevice`),
not which source is selected. Head half (its author): the hooks' word beats that answer when they
disagree; two of four new checks seen failing with broken variants. **Not exercised:** `CameraSource` and a
real device; the head's checks inject the answer.

**17. Major — quit reconciliation blocked its own callbacks.** Accepted on reading. Quit is answered
"later" by the app delegate while a press is unsettled, and settled on the run loop for up to 0.6 s with
the monitors running; the outcome is logged. **Not exercised at all:** it needs a real desktop and a real
quit.

**18. Major — Board and Paint, adjacent sequences.** Accepted; fixed by their author (both Board hands
opening on one frame: 17.2 px off before, 0 after; Paint's evicted art after a clear). **Not done:** a
release delivered late is still paired with the other hand's newest pose; that needs the reader to carry
both poses at the release.

**19. Major — Water's review 09 findings 12 to 14 and its part of 15.** Fixed by its author in `cdf4f54`: see
that commit and R-10.

**20. Minor — the network handover cleared the stream twice and named the wrong sender.** Verified
(`routing.handsHaveOneOwnerAtATime`, on the ownership rule taken out of the socket code). Giving the hands
up and taking them over are two steps; the name is said on every change of owner; pictures, clock answers
and the name are the owner's only. **Not exercised:** two real senders.

**21. Minor — the packager chose paths from the working directory.** Verified by comparing both ways of
choosing on the commit packaged (602 files each). Tracked files are chosen from the commit's own tree; the
tree is derived from the commit read; a failed `git config` stops the tool.

## From sections A to C, outside the numbered findings

* **A.2, packets lost in transit.** Not changed. Two shallow samples 25 ms apart with nothing delivered
  between them still begin a pinch: the rule cannot tell lost packets from a slow stream, and where to put
  that line is the trade-off the reviewer says needs labelled near-touches and shallow clicks.
* **A.4, "A holding at 0, B at 1.4, hands at −1.4 and 0.72".** Kept on purpose. "The first is new and the
  second is A" costs 2.22 against 2.08, inside the margin, and A's hold ends. The older rule continued
  both. A hand 1.4 hand sizes from where it was a packet ago is not a case to guess in; what would make the
  engine prefer "both moved" properly is a cost for an identity seen a moment ago being absent, which the
  model does not have. Not built.
* **B, Targets.** Fixed: ages are counted to the same instant the frame is dated with. **Not done:** a
  replay at another speed adds recording-time dwell to host-time age without converting.
* **B, scene sizing.** `sceneView.aChangeOfShapeIsMappedPerAxis` now requires the exact pixel size.
* **C.** The limitations listed for the delegated checks were given to their authors with the findings; the
  sound, instrument, Board, Paint and particles checks were strengthened as the review asks (raw samples
  and per-source starts, bends and controllers counted apart, a nontrivial expected pose, sparks counted
  by pinch). The head's hand-side adapter and a real-reader begin for Targets were not built.

## What the next evidence is

* **The desktop button: the Mac.** `AIRCONTROL_POINTER_LOG=<file>` writes every post, every mouse event the
  monitors see, every change in the button's reading, every step of a press and every stop, with times.
  The session and its order are in `apps/AirControlLab/README.md` ("The first session on the real
  desktop"). It is an observation session; clicking stays off until its log has been read.
* **Watching a pinch: the phone and labelled hands.** Not started. What to record is in the review's
  section E.
* **Crossing a change of owner: the orderings the reviewer named are now checks** on the real reader and
  pipeline. They are scripted; how often the orderings occur with a phone is not known.

## Verification

| What | How | Result |
|---|---|---|
| Engine | `swift test --filter ACInteractionTests`, clean worktree | 110 pass (103 before) |
| New engine tests against the engine as reviewed | the test file on a worktree of `207bc5e` | 6 of 7 fail there, each on the assertion it was written for; the 7th does not compile (`cancelAll(after:)`) |
| Takes, pinch by pinch | `pinchdiff.py`, eight streams | 393 records, none gone, new or moved |
| App, `0e94be8` | clean worktree, self-test on eight streams | 8 of 8 exit 0; delivered events 130/141/157/152 and 133/141/155/152, as before |
| App, everything after it | clean worktree, the same | see R-10 |
| New reader checks against the reader as reviewed | the check file on a worktree of `207bc5e`, two fields stubbed | six of six fail there: the three-armed pinch (delivered as "bvP kP e" in every arm), the fence through a packet without the hand (the hand is missing on the gap frame and a fist is shown on each of the 120 frames after it), the fence for what was held, the time on the pose ("moved 0.0 since it was read"; a release stamped with its frame's time), the quick click (commit age 0.100 s, the release's 0), and the tightened `aPinchBegunAfterTheChangeIsTheNewConsumers` (that one only because the stubbed `fenced` is never set) |
| New pointer checks against the class as reviewed | not run | the class as reviewed does not compile against the stand-in desktop the checks use |
