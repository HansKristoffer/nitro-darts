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

A manual turn change waits for the old tracked darts to leave and consumes their clear locally. A clear on an incomplete visit can be a fallen dart or an early retrieval, which look the same. The match screen gives the player 8 seconds to throw again before it passes the turn. That time is a guess to tune at the board: a next player who throws sooner scores for the previous one. Completed visits and busts advance automatically.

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

## Network-first scoring on real footage · 2026-12-31

The synthetic suite scored 244/244 while players still reported missed darts, phantom darts and visits stuck on "pull darts". `tests/vision/real` now replays public [dartscribe](https://huggingface.co/datasets/geforcefan/dartscribe) sessions: a Winmau Blade 6 filmed by steep ring-mounted 720p webcams, with labelled impacts and hands pulling the darts. Each camera plays its whole session on one calibration and one empty board, using the bundled network's real predictions.

| 27 sessions, 5,583 dart views | Before (`16e1513`) | One network | Two networks |
| --- | ---: | ---: | ---: |
| **Errors per dart** (wrong + missed + phantom) | 59.5% | 6.84% | **2.26%** |
| Correct bed | 2,859 | 5,249 | 5,475 |
| Wrong bed | 291 | 70 | 66 |
| Missed | 2,433 | 264 | 42 |
| Phantom scores | 598 | 48 | 18 |
| Visits without any error | 617 / 1,938 | 1,613 / 1,938 | 1,824 / 1,938 |
| Visits never cleared | 29 | 6 | 0 |
| Median time from still dart to score | 0.43 s | 0.23 s | 0.23 s |

`label-errors.json` lists 27 darts and 2 visits left out for all three. An agent checked each against the pictures: the label sits where no camera shows a dart, the tip is plainly in another bed, or the visit starts with darts in the board. With them included, one network has 7.87% errors and two have 3.28%.

### What was wrong

- **The weaker detector decided.** Shaft tracing chose the dart and the network could only adjust it. Where the network saw nothing, the traced shaft was right 5 times in 123. Where both agreed, the network was closer at every distance. Phantom scores then used up the visit's three slots, so real darts were missed.
- **Visits stuck in `pull_darts`.** A camera that sagged about 3 px, or a lamp switched during a visit, left pulled darts looking present. Nothing scored until someone recaptured the empty board.
- **Reversed shafts.** A dart found by the network alone was stored with its flight pointing at the camera. Removal tracking then watched bare board.
- **Black points on black beds** are invisible, so evidence at the point alone rejected good predictions.

### How it works now

Two networks look at each settled board:

- The **tip network** (CoreML, bundled before) sees one picture and reports every tip.
- The **arrival network** (`DartArrivalModel`, 1.25 MB, plain Swift) compares the board before and after the throw and points at the tip that is new. It often places a hidden tip from the barrel alone.

`DartTipMatcher` combines them:

1. Both see the new tip within 8 mm: score the middle. Their errors are independent.
2. Only the arrival network sees it: score it if a standing dart within 100 mm could hide the tip. The match screen marks unsure scores for review.
3. Only the tip network sees it: score it if the board was empty, since nothing hides a first dart.

Both use the same confidence limit, 0.25. While a hand pulls darts, both have to agree. Shaft tracing scores only without a network, or when the tip network saw a dart within 12 mm. A clear dart scores after 0.15 s of calm. Changes over 3.5% of the board wait 1.2 s for a hand to leave. The empty board is photographed again when neither network sees a dart twice and the calibrated beds are in place. A shaft that cannot be placed sets `unread_dart`, and the app asks for the score.

### No button for the empty board

The engine used to look for an empty board once, 1.5 s after a restored calibration, and then waited for Capture Empty Board. It now looks twice a second until it finds one: the tip network sees no dart, the calibrated beds are in place, and two looks in a row match. Until then the state is `clear_board` (darts seen) or `needs_reference`. The manual capture remains under Advanced settings for a board the engine cannot recognise.

- **Same accuracy without the button.** The full replay no longer captures anything by hand: all 81 camera sessions found their own empty board, with 2.26% errors as before.
- **The tip network can be trusted here.** It saw darts in 5,664 of 5,676 photos that should have some, and none in 1,941 of 1,944 empty ones. In all 15 exceptions the label was wrong, not the network. It was trained on this dataset.
- **A turned number ring** swaps red and green under the numbers. Three of 27 sessions have one, and the bed check refused them. It now accepts both.
- **Set up with darts in the board** (`--fresh`, 399 starts, then hands pulling them): 2.69% errors, against 2.00% for the same visits with one setup per session. Two starts, one very dark and one against the light, found no empty board.
- **Asking for 32 visible beds instead of 20** kept more hands out, but refused dark boards: 5.64% errors. A hand that slips in is replaced once it leaves.

### Finding the 20

Ring colours repeat every two sectors, so Auto Rings guessed that the 20 points up in the picture and asked for a tap. The office camera hangs upside down, which turned every score by 180°. `DartNumberRing` now compares the ring of numbers with 20 small averaged pictures (7.5 KB) in all 20 positions. If the best position does not clearly win, the app still asks for the tap.

Judged on 459 pictures (27 sessions, 3 cameras, with and without darts), each turned six ways, with numbers averaged from the other sessions:

| Pictures | 20 found | Wrong and sure |
| --- | ---: | ---: |
| As recorded | 2,754 of 2,754 | 0 |
| Blurred | 2,754 of 2,754 | 0 |
| 45% brightness | 2,754 of 2,754 | 0 |
| Enlarged to 1080p | 2,754 of 2,754 | 0 |
| Numbers painted over | asks every time | 0 |

- These start from a known ring fit. Auto Rings has to find the rings first: 2,529 of 2,754, up from 2,140 now that it searches in more directions. A dart over the bull causes most of the rest. At 45% brightness it finds the rings in only 71.
- The app also searches by itself with a USB-C camera. It sets the calibration only after two looks agree within 0.4% of the picture, and it never replaces one that still fits within 1%. The rules are tested in `src/darts/boardSearch.test.ts`, not on a live camera.
- **"The 20 is nearest the camera" was not used.** Colours leave steps of 36°, so a camera more than 18° from 12 o'clock would pick the wrong number without noticing.
- The numbers come from one board model, a Blade 6. Another typeface may need the tap.

### Tried and dropped

| Idea | Result |
| --- | --- |
| Average a mirrored look | 98.40% → 98.54% right beds for twice the work |
| One limit of 0.35 for every rule | phantoms tripled |
| Never score a traced shaft | no gain, and it broke the lateral offset check |
| Guess a hidden tip anywhere | 37 phantoms, mostly hands |
| Wait for hands above 2.5% of the board | no gain, and 5% of scores took 1.3 s |

### Limits

- Each session was judged with arrival weights that never saw it, but it is the same rig and the same three cameras. The rules were tuned on half of the sessions (2.02%). The other half (2.50%) helped choose the last three, so it is no longer untouched.
- The tip network was trained on dartscribe, and which sessions it held out is not recorded. Treat the comparison as sound and the absolute accuracy as optimistic for the office board.
- The footage is stills held for 2.5 s, and 0.6 s for hands. It has no impact motion, 1080p detail or Brio exposure drift.
- The remaining errors are mostly tips hidden behind another dart. A second camera is the real fix.
- Nothing here has been built for iOS or timed on the iPad.

### Run it

```sh
hf download geforcefan/dartscribe --repo-type dataset --local-dir DATASET   # 2 GB
pip install -r tests/vision/real/requirements.txt
python tests/vision/real/predict.py DATASET TIPS --jobs 12
tests/vision/real/run.sh DATASET TIPS --visits 999 --split tune --arrival 'X{fold}.bin'
```

`tools/arrival/README.md` explains how to train `X0.bin` and `X1.bin`. Replay full sessions (`--visits 999`): stuck visits only show up there.
