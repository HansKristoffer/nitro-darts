# NitroDarts visit tracking · 2026-12-29

Run `bash tests/vision/run.sh` and `bash tests/vision/run.sh --automatic`. Both include the visit checks. Use `--audit-visits` to stop after those checks. Run `bun test` for the match rules and `bun run typecheck` for the app.

## Replay results

Swift 6.2 on Linux used synthetic 1280×720 frames, padded BGRA and a 30 fps clock. The model was absent except for injected predictions. The baseline uses the original tracking logic with the replacement threshold set to 50% in both frame paths. That change alone reproduced the same 15 failures seen at 40%.

| Scenario | Baseline | Updated |
| --- | --- | --- |
| Pull both blocking darts and leave a hidden BULL | 1/8 correct | 8/8 correct |
| Pull one blocker and leave DBULL plus a hidden BULL | 3/8 correct, including two wrong scores among the failures | 8/8 correct |
| End Turn with a DBULL still embedded | Repeated DBULL | Stayed silent until removal |
| Restore calibration with no model and an embedded dart | Stored occupied image as empty | Waited for explicit capture |
| Offset model prediction by 7.5 mm sideways at 0.49 confidence | BULL | DBULL |
| Two darts before one settle | Only D20 without manual scan | D20 and D3 automatically |

The hidden-dart replays start with DBULL and BULL, then leave a newly visible BULL at (11, −3) mm. They vary shaft slope and check the score history, visible overlay markers and final clear. Additional controls remove either dart with no third one behind it, including small camera shifts. The suite also checks shifted inner bulls, three simultaneous arrivals and the next player's first throw.

## How tracking works

Each score keeps a marker, shaft bounds and a separate visibility flag. Both frame formats compare the shaft against the occupied and empty frames after registration. For nearly parallel replacements the tracker checks for a continuous stretch of the old flight returning to background. Retrieval triggers a scan against the empty board that excludes surviving shafts. Extra unexplained foreground can schedule another scan on the next calm frame.

A manual turn change waits for the old tracked darts to leave and consumes their clear locally. A clear on an incomplete visit keeps the player active. Check the score after a fallen dart and use End Turn for intentional early retrieval. Completed visits and busts advance automatically.

## Remaining device checks

These fixtures do not measure Brio accuracy, actual CoreML output or iPad latency. Test a real cluster at the bull, ordinary pulls with no hidden dart, a dart that falls out and retrieval during exposure changes. Check both player totals and the camera overlay. A single view cannot distinguish identical silhouettes or infer throw order when several darts arrive before one settle. Manual corrections remain necessary for ambiguous positions and order-sensitive scores.

## Detection recovery · 2026-12-30

The user reported that new darts sometimes stopped registering until Capture Empty Board. The private iPad photo replay also exposed duplicate S9 on IMG_0031. With the Mac offline, additional synthetic sequences reproduced two failure mechanisms, without establishing that either explains all failures in the private recordings:

- A chromatic shaft with nearly unchanged luminance was detectable manually but never triggered automatic analysis. Its removal also left the track behind. A manually advanced visit could then stay in `pull_darts`.
- Brightening all or part of an already scored S9 dart produced a second S9, S14 or S11 in six of eight appearance variants. Classical exclusion previously ran only during explicit reconciliation, and ML association used separate tip-distance checks.

`RecoveryChecks.swift` exercises arrivals, long settled observation, appearance changes, retrieval and the following visit in both RGB and padded BGRA. It also checks model-assisted barrel rejection, two distinct shafts 4 or 7 mm apart, a transient colour change, silent removal after manual advance, preservation of the original empty reference and diagnostic persistence.

The engine now audits sampled RGB once a second while calm, using exposure and translation compensation. Colour evidence is reconfirmed after settling before the normal detection/presence logic runs. This does not refresh the empty reference. Every detection path associates proposals with tracked shafts; a proposal down an existing barrel must not create another score, while nearby shafts with distinct directions remain eligible.

With training collection enabled, replacing an existing reference saves `empty.png`, `before.png`, `current.png` and `diagnostic.json` before the old state is reset. These bounded local diagnostic files have no training-label filename. They preserve detector settings, calibration and physical track visibility so the next reported stall can be replayed rather than inferred from a successful capture.

Actual CoreML/iPad photo replay and a signed iPad build remain required when the Mac returns. The new synthetic appearance-change checks must not be reported as verification that the specific IMG_0031 duplicate is fixed.

Local verification: both default and automatic replay modes passed 160/160 exact-bed and 84/84 stress throws, all visit checks and the new RGB/BGRA recovery checks. All 28 Bun tests and TypeScript passed. The SDK upgrade check reported no pending migrations. These engine changes have not been built or installed on the iPad.
