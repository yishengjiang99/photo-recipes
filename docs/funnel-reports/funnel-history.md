# ProTune funnel re-check — history

## Stated baseline (user's own analysis, 2026-09-19 → 2026-10-06)
68 sessions → 45 camera opens → 33 optimize starts → 31 successes.
Conversions: sessions→camera 66.2%, camera→optimize-start 73.3%, start→success 93.9%.

## Method validation — FIRST RUN 2026-10-18 (proof run)
Telemetry read successfully: `ssh grepawk` (via egress-proxy ProxyCommand, key ~/.ssh/grepawk) → MySQL `telemetry_events` on photo.grepawk.com (db photo_recipes), SELECT only. Server timestamps are UTC; /etc/photo-recipes.env is not bash-sourceable (unquoted RESEND_FROM) — MYSQL_* lines were extracted separately; no credentials printed/stored.

The stated baseline could NOT be reproduced from the current table with any standard variant tried:
- distinct session_id, all platforms, UTC window: 211 / 89 / 53 / 51 (42.2% / 59.6% / 96.2%)
- distinct session_id, all platforms, PT window: 237 / 95 / 56 / 54 (40.1% / 58.9% / 96.4%)
- distinct session_id, iOS only, UTC: 102 / 74 / 45 / 43 (72.5% / 60.8% / 95.6%)
- distinct session_id, iOS only, PT: 121 / 80 / 48 / 46
- distinct anon_id, all platforms, UTC: 114 / 48 / 26 / 24 (42.1% / 54.2% / 92.3%)
- distinct anon_id, iOS only, UTC: 71 / 41 / 22 / 20
- raw event counts, UTC: — / 156 / 136 / 123
Also tried (none reproduce 68/45/33/31): snapshot timing at hourly cutoffs on Oct 6–7, received_at cutoff (no late rows), sessions with ≥2/≥3 events, "meaningful-event" sessions, excluding the 4 heaviest anon_ids (111 / 45 / 23 / 21), sliding 7-day windows, app_version slices (app_version is only populated on non-funnel events, so it cannot stage the funnel).
Conclusion: the user's 68/45/33/31 likely came from a cut that is not recoverable from the table as it stands today. OPERATIONAL BASELINE going forward = the task's primary definition applied to the baseline window, so all comparisons are like-for-like:
- Definition: distinct session_id per stage, all platforms, PT calendar windows, stages = any event / camera_open / auto_optimize_start / auto_optimize_success.
- Operational baseline (PT window 2026-09-19 → 2026-10-06): 237 / 95 / 56 / 54 → 40.1% / 58.9% / 96.4%.

## Run 2026-10-18 (proof run) — window 2026-10-11 → 2026-10-17 PT (trailing 7 complete days)
Primary definition: 257 sessions → 130 camera opens → 4 optimize starts → 68 successes.
Conversions: sessions→camera 50.6%, camera→optimize-start 3.1%, start→success n/a (68 successes vs 4 starts — impossible as a real funnel).
iOS only: 215 / 129 / 3 / 67. anon_id all platforms: 196 / 91 / 4 / 59.
Daily distinct sessions (PT): Oct 11: 15, 12: 15, 13: 70, 14: 27, 15: 28, 16: 17, 17: 85.

### Finding: instrumentation break, NOT a real conversion collapse
- `auto_optimize_start` events fell off a cliff from 2026-10-09 PT (Oct 8: 57 starts / 104 successes; Oct 9: 5/28; Oct 10: 1/45; Oct 12–16: 0 starts every day) while `auto_optimize_success` kept firing.
- In the current week, start events appear only from app_version 1.2 (and NULL-version rows); v1.3/v1.4/v1.5 emit ZERO starts but plenty of successes (42/29/16 success events by version). New events appeared instead: `ao_tap` (48 distinct sessions this week), `auto_optimize_verify`, `optimize_photo_captured`, `optimize_capture_abandoned` — the Auto Optimize flow was re-instrumented alongside the v1.3–v1.5 chrome/AO work.
- Real optimize completion did NOT collapse: camera→success = 68/130 = 52.3% this week vs 54/95 = 56.8% operational baseline; sessions→success 26.5% vs 22.8%.
- sessions→camera moved +10.5pp vs operational baseline (50.6% vs 40.1%) and −15.6pp vs stated baseline (66.2%) — under the 20pp reporting threshold either way. No genuine stage qualifies.

### Reported to user (last reported figures)
2026-10-18: reported the stop-condition finding — the optimize-start stage is no longer like-for-like (start event dropped in v1.3+, replaced by ao_tap/auto-run instrumentation) and the baseline needs resetting before the start/success stages can be compared again; also reported that the stated 68/45/33/31 baseline could not be reproduced from today's table (operational same-definition baseline 237/95/56/54 recorded above). Do NOT re-announce this same instrumentation break / baseline mismatch on later runs unless the definition changes again or a NEW stage movement appears under a reset baseline.
Last reported stage figures: sessions→camera 50.6% (130/257, week Oct 11–17 PT).

## Revenue funnel — FIRST READING 2026-10-18 (window 2026-10-11 → 2026-10-17 PT, same trailing-7-complete-days definition)
Method cross-check: primary funnel reproduced the proof run exactly (257 / 130 / 4 / 68), so the window handling is validated.
Revenue stages (distinct session_id per stage, all platforms, independent stage counts as in the primary definition):
- auto_optimize_success: 68 sessions (67 iOS + 1 web; 144 events)
- paywall_view: 69 sessions (67 iOS + 2 web; 91 events) — exceeds successes because paywall also opens via quota/settings/push/upgrade triggers (paywall_trigger: 92 sessions; paywall_view props had_success=1 for 59 sessions, =0 for 9, NULL for 4)
- trial_start: 0 sessions, 0 events — and ZERO rows all-time in telemetry_events. Event contract (remote main 184ab0a9): `trial_start` is emitted ONLY by the web Stripe success page (src/pages/Success.tsx, when verify returns status='trialing'); iOS emits NO first-party trial event — an iOS trial is only flagged to the Meta SDK (MetaEvents.logSubscriptionPurchase isTrial → AppEvents "StartTrial", StoreKitManager.swift), never to telemetry_events. purchase_success on iOS carries plan+source only, no trial flag. So the trial stage is unmeasurable from first-party telemetry for iOS, by construction.
- purchase_success: 2 sessions (both iOS; 2 events). All-time total is only 4 purchase_success rows ever (2026-10-05 yearly/storekit, 10-08 monthly/storekit v1.3, 10-13 monthly/storekit v1.4, 10-17 legacy-format with plan/source NULL).
Stage conversions (independent-count method): success→paywall_view 101.5% (not a true chained rate — see above), paywall_view→trial_start 0.0%, trial_start→purchase n/a, paywall_view→purchase_success 2.9% (2/69).
Supporting stages in window: paywall_plan_select 11 sessions (9 iOS + 2 web), purchase_start 11 sessions (9 iOS + 2 web), checkout_redirect 2 web sessions, paywall_dismiss 19 iOS sessions, purchase_restore 2 iOS sessions. purchase_cancelled / purchase_pending / purchase_failed / purchase_fail: ZERO events in window — 11 purchase_start sessions produced no recorded outcome event other than the 2 successes.
Same-session chaining caveat: success∩paywall_view = 58 sessions; success∩purchase_success = 0; paywall_view∩purchase_success = 2. The week's 2 purchases came from sessions that viewed the paywall but recorded no auto_optimize_success in that same session (purchase happened in a later session than the success), so a strict same-session chain reads 68 → 58 → 0 → 0 and understates revenue. The independent-count method above is the recorded series.
Revenue baseline going forward = this reading: 68 → 69 → 0 → 2. Last reported to user: 2026-10-18 (this first reading, via the revenue-funnel task).

## Run 2026-10-19 — window 2026-10-12 → 2026-10-18 PT (trailing 7 complete days)
Method validated again this run: same definition reproduced the prior window exactly (Oct 11–17 PT: 257 / 130 / 4 / 68) and the operational baseline exactly (PT 2026-09-19 → 2026-10-06: 237 / 95 / 56 / 54). Read via SSH CONNECT-proxy tunnel to grepawk → MySQL telemetry_events, SELECT only; PT windows converted to UTC (PDT, +07:00 boundaries).
Primary definition: 272 sessions → 134 camera opens → 3 optimize starts → 68 successes.
Conversions: sessions→camera 49.3% (134/272), camera→optimize-start 2.2% (3/134), start→success n/a (68 vs 3 — instrumentation break, denominator <10).
Daily distinct sessions (PT): Oct 12: 15, 13: 70, 14: 27, 15: 28, 16: 17, 17: 85, 18: 30.
Comparison: sessions→camera +9.2pp vs operational baseline (40.1%), −16.9pp vs stated baseline (66.2%), −1.3pp vs last reported (50.6%, Oct 11–17) — under the 20pp threshold on every comparison. Camera→success 50.7% (68/134) vs 56.8% operational baseline; sessions→success 25.0% vs 22.8%.
Optimize-start stage: still NOT like-for-like — the already-reported (2026-10-18) instrumentation break. Starts by version this week: NULL 1 session, v1.2 1 session, v1.6 1 session (4 events — the restored auto_optimize_start emission from 2cbdc31e appearing only in the then-unreleased 1.6 build; v1.6 build 84 was WAITING_FOR_REVIEW throughout this window and went READY_FOR_SALE on 2026-10-19 at the 10:15 PDT review-watch check, after the window closed — so the Oct 19–25 window will be the first with 1.6 live, and the start-stage baseline question should be revisited then). ao_tap: 50 sessions / 96 events. Do NOT re-announce the break; no reset baseline yet because 1.6 has not shipped.
Verdict: no stage qualifies under the speaking rule (≥20pp vs BOTH baselines AND last reported, denominator ≥10). Silent run — figures recorded only.

### Revenue funnel — Run 2026-10-19 (same window, same method, independent stage counts)
- auto_optimize_success: 68 sessions (135 events)
- paywall_view: 73 sessions (97 events) — success→paywall 107.4% (artifact of extra paywall entry points, as before)
- trial_start: 0 sessions, 0 events — still ZERO rows all-time in telemetry_events. Not exception (a).
- purchase_success: 2 sessions (2 events; Oct 13 PT v1.4 iOS, Oct 17 PT version NULL iOS) — paywall_view→purchase_success 2.7% (2/73) vs revenue baseline 2.9% (2/69). Not exception (b) (weekly distinct sessions 2 < 5). All-time purchase_success total is now 5 rows / 5 distinct sessions (was 4 rows as of 2026-10-18).
Supporting (distinct sessions / events): paywall_trigger 96 / 180, paywall_plan_select 11 / 20, purchase_start 11 / 19, checkout_redirect 1 / 1, paywall_dismiss 19 / 30, purchase_restore 2 / 2, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.
Revenue verdict: no stage moved ≥20pp vs both the revenue baseline (68 → 69 → 0 → 2, Oct 11–17) and the last reported figures (same reading), and neither one-time exception fired. Silent run — figures recorded only.
Last reported figures unchanged: sessions→camera 50.6% (130/257, Oct 11–17 PT) plus the 2026-10-18 instrumentation-break / baseline-reset report and the 2026-10-18 revenue first reading.

## METHOD CORRECTION — 2026-10-20 (read before any future run)
The telemetry_events table is SHARED across apps (column `app`: photo-recipes 9,774 rows, omr-sheet-cam 472, grepawk-photos 34). All historical queries above counted every app. Rules from now on: ALWAYS filter app='photo-recipes'. Known contamination: purchase_success all-time for ProTune = 4 rows, not 5 (id 8785, Oct 17, is omr-sheet-cam — a Music Reader purchase). Revenue-stage counts in windows including Oct 17 carry small omr additions (paywall_view +3 sess, paywall_trigger +27 sess in Oct 13-19); the sessions denominator carried +72 omr sessions in Oct 13-19 (ProTune-only sessions 224; sessions->camera ProTune-only = 68.3%). camera_open / auto_optimize_* counts are unaffected (omr emits none). Stripe web sales: checkout starts exist (Oct 11, Oct 13) but NO stripe purchase_success is ever recorded — the web success path does not emit it; Stripe revenue must be read from Stripe, never inferred from telemetry. ASC remains the App Store revenue ledger of record.

## Daily run 2026-10-20

Method: first daily run under the 2026-10-20 correction — all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's trailing-7 sessions→camera (ProTune-only) reproduces the correction note's figure exactly (153/224 = 68.3%). Comparisons against the operational baseline and last reported figures are NOT like-for-like for session-denominator stages (the old counts included omr-sheet-cam / grepawk-photos sessions); camera_open / auto_optimize_* stage counts are unaffected by the filter.

### Trailing 7 complete days — window 2026-10-13 → 2026-10-19 PT
Primary definition: 224 sessions → 153 camera opens → 11 optimize starts → 78 successes.
Conversions: sessions→camera 68.3% (153/224), camera→optimize-start 7.2% (11/153), start→success n/a (78 successes vs 11 starts — start stage still under-counted, but recovering: starts by version = v1.6 9 sessions, v1.2 1, NULL 1; v1.6 went live 2026-10-19, so only the last day of this window carried the restored emission). ao_tap: 55 sessions / 101 events.
Daily distinct sessions (PT): Oct 13: 69, 14: 27, 15: 27, 16: 16, 17: 18, 18: 28, 19: 39. (Oct 17 reads 18 ProTune-only vs 85 in the old all-apps series — the difference is omr-sheet-cam's Oct 17 volume.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=117 events, median 1,075 ms, p95 16,521 ms.

### Revenue — same window, independent stage counts
- auto_optimize_success: 78 sessions (148 events)
- paywall_view: 80 sessions (102 events) — success→paywall 102.6% (extra paywall entry points, as before)
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 2 sessions (2 events) — paywall_view→purchase_success 2.5% (2/80). Not exception (b) (2 < 5). All-time ProTune purchase_success = 4 rows / 4 sessions.
Supporting (distinct sessions / events): paywall_trigger 79 / 102, paywall_plan_select 11 / 20, purchase_start 11 / 19, checkout_redirect 1 / 1, paywall_dismiss 22 / 31, purchase_restore 2 / 2, purchase_cancelled 2 / 4, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-20 (through ~17:22 PDT)
46 sessions → 16 camera opens → 4 optimize starts → 4 successes. Conversions: sessions→camera 34.8% (16/46, partial day, small n). Revenue today: paywall_view 4 sessions, paywall_trigger 3, paywall_plan_select 1, purchase_start 1, paywall_dismiss 2, checkout_redirect 1, trial_start 0, purchase_success 0. ao_tap 4 sessions.

### Verdict
Silent run. sessions→camera 68.3% vs last reported 50.6% is +17.7pp (under the 20pp threshold) and is not like-for-like anyway (app filter changed the denominator); the ≥20pp-vs-operational-baseline gap (+28.2pp) is a method artifact of removing 72 non-ProTune sessions from the Oct 13–19 denominator, not a stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 2 < 5). Figures recorded only; last reported figures unchanged.

## Daily run 2026-10-21

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 13–19 PT distinct sessions 224 (yesterday's trailing-7 figure), and that window's success latency median 1,075 ms / p95 16,521 ms (nearest-rank) exactly as reported on 2026-10-20.

### Trailing 7 complete days — window 2026-10-14 → 2026-10-20 PT
Primary definition: 209 sessions → 125 camera opens → 20 optimize starts → 66 successes.
Conversions: sessions→camera 59.8% (125/209), camera→optimize-start 16.0% (20/125), start→success n/a (66 successes vs 20 starts — start stage still under-counted, but recovering: starts by version = v1.6 18 sessions, v1.2 1, NULL 1; v1.6 has been live since 2026-10-19, so only the last two days of this window carried a full day of the restored emission, and older versions still emit success without start). ao_tap: 49 sessions / 76 events.
Daily distinct sessions (PT): Oct 14: 27, 15: 27, 16: 16, 17: 18, 18: 28, 19: 39, 20: 54.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=98 latency-bearing events (of 120 success events), median 900.5 ms, p95 18,629 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 66 sessions (120 events)
- paywall_view: 62 sessions (72 events) — success→paywall 93.9%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 2 sessions (2 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6) — paywall_view→purchase_success 3.2% (2/62). Not exception (b) (2 < 5). All-time ProTune purchase_success = 5 rows / 5 sessions (the Oct 20 v1.6 purchase is new since the 2026-10-20 run's all-time count of 4).
Supporting (distinct sessions / events): paywall_trigger 60 / 70, paywall_plan_select 9 / 15, purchase_start 9 / 14, checkout_redirect 1 / 1, paywall_dismiss 20 / 22, purchase_restore 1 / 1, purchase_cancelled 2 / 4, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-21 (through ~17:22 PDT)
13 sessions → 11 camera opens → 7 optimize starts → 7 successes. Conversions: sessions→camera 84.6% (11/13, partial day, small n). Revenue today: paywall_view 5 sessions, paywall_trigger 5, paywall_dismiss 4, paywall_plan_select 0, purchase_start 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 5 sessions / 11 events.

### Verdict
Silent run. sessions→camera 59.8% vs last reported 50.6% is +9.2pp, and vs the operational baseline 40.1% is +19.7pp — under the 20pp threshold on both, and the baseline comparison remains not like-for-like after the 2026-10-20 app-filter correction. camera→optimize-start (16.0%) reflects the known, already-reported instrumentation break and its v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 2 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-22

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 14–20 PT distinct sessions 209 with stages 125 camera / 20 starts / 66 successes, and that window's success latency n=98, median 900.5 ms / p95 18,629 ms, exactly as reported on 2026-10-21.

### Trailing 7 complete days — window 2026-10-15 → 2026-10-21 PT
Primary definition: 200 sessions → 121 camera opens → 28 optimize starts → 61 successes.
Conversions: sessions→camera 60.5% (121/200), camera→optimize-start 23.1% (28/121), start→success n/a (61 successes vs 28 starts — start stage still under-counted, but recovering: starts by version = v1.6 26 sessions, v1.2 1, NULL 1; v1.6 has been live since 2026-10-19, so the last three days of this window carried the restored emission, and older versions still emit success without start). ao_tap: 43 sessions / 77 events.
Daily distinct sessions (PT): Oct 15: 27, 16: 16, 17: 18, 18: 28, 19: 39, 20: 54, 21: 18.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=106 latency-bearing events (of 123 success events), median 812 ms, p95 21,192 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 61 sessions (123 events)
- paywall_view: 59 sessions (69 events) — success→paywall 96.7%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 2 sessions (2 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6) — paywall_view→purchase_success 3.4% (2/59). Not exception (b) (2 < 5). All-time ProTune purchase_success = 5 rows / 5 sessions.
Supporting (distinct sessions / events): paywall_trigger 57 / 67, paywall_plan_select 9 / 15, purchase_start 9 / 14, checkout_redirect 1 / 1, paywall_dismiss 23 / 26, purchase_restore 1 / 1, purchase_cancelled 2 / 4, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-22 (through ~17:27 PDT)
8 sessions → 7 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 87.5% (7/8, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 2 events.

### Verdict
Silent run. sessions→camera 60.5% vs last reported 50.6% is +9.9pp — under the 20pp threshold; vs the operational baseline 40.1% it is +20.4pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction, and the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures. camera→optimize-start (23.1%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 2 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-23

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 15–21 PT distinct sessions 200 with stages 121 camera / 28 starts / 61 successes, and that window's success latency n=106, median 812 ms / p95 21,192 ms, exactly as reported on 2026-10-22.

### Trailing 7 complete days — window 2026-10-16 → 2026-10-22 PT
Primary definition: 185 sessions → 111 camera opens → 33 optimize starts → 59 successes.
Conversions: sessions→camera 60.0% (111/185), camera→optimize-start 29.7% (33/111), start→success n/a (59 successes vs 33 starts — start stage still under-counted, but recovering: starts by version = v1.6 31 sessions, v1.2 1, NULL 1; older versions still emit success without start). ao_tap: 45 sessions / 83 events.
Daily distinct sessions (PT): Oct 16: 16, 17: 18, 18: 28, 19: 39, 20: 54, 21: 18, 22: 12.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=117 latency-bearing events (of 130 success events), median 849 ms, p95 21,192 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 59 sessions (130 events)
- paywall_view: 52 sessions (63 events) — success→paywall 88.1%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 2 sessions (2 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6) — paywall_view→purchase_success 3.8% (2/52). Not exception (b) (2 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions at run time (the 6th is today's Oct 23 purchase, outside this window — see below).
Supporting (distinct sessions / events): paywall_trigger 50 / 61, paywall_plan_select 8 / 14, purchase_start 8 / 13, checkout_redirect 1 / 1, paywall_dismiss 23 / 27, purchase_restore 1 / 1, purchase_cancelled 2 / 4, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-23 (through ~17:22 PDT)
9 sessions → 6 camera opens → 4 optimize starts → 4 successes. Conversions: sessions→camera 66.7% (6/9, partial day, small n). Revenue today: paywall_view 4 sessions, paywall_trigger 3, paywall_plan_select 1, purchase_start 1, paywall_dismiss 3, checkout_redirect 0, trial_start 0, purchase_success 1 (yearly/storekit, v1.6, iOS). ao_tap 3 sessions / 13 events.

### Verdict
Silent run. sessions→camera 60.0% vs last reported 50.6% is +9.4pp — under the 20pp threshold; vs the operational baseline 40.1% it is +19.9pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (29.7%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 2 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-24

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 16–22 PT distinct sessions 185 with stages 111 camera / 33 starts / 59 successes, and that window's success latency n=117, median 849 ms / p95 21,192 ms, exactly as reported on 2026-10-23.

### Trailing 7 complete days — window 2026-10-17 → 2026-10-23 PT
Primary definition: 182 sessions → 107 camera opens → 38 optimize starts → 57 successes.
Conversions: sessions→camera 58.8% (107/182), camera→optimize-start 35.5% (38/107), start→success n/a (57 successes vs 38 starts — start stage still under-counted, but recovering: starts by version = v1.6 36 sessions, v1.2 1, NULL 1; older versions still emit success without start). ao_tap: 43 sessions / 88 events.
Daily distinct sessions (PT): Oct 17: 18, 18: 28, 19: 39, 20: 54, 21: 18, 22: 12, 23: 13.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=130 latency-bearing events (of 141 success events), median 864 ms, p95 19,483 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 57 sessions (141 events)
- paywall_view: 51 sessions (59 events) — success→paywall 89.5%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 3 sessions (3 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6, Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 5.9% (3/51). Not exception (b) (3 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 48 / 56, paywall_plan_select 8 / 14, purchase_start 8 / 13, checkout_redirect 1 / 1, paywall_dismiss 26 / 30, purchase_restore 1 / 1, purchase_cancelled 2 / 4, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-24 (through ~17:22 PDT)
15 sessions → 8 camera opens → 5 optimize starts → 5 successes. Conversions: sessions→camera 53.3% (8/15, partial day, small n). Revenue today: paywall_view 1 sessions, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 5 sessions / 14 events.

### Verdict
Silent run. sessions→camera 58.8% vs last reported 50.6% is +8.2pp — under the 20pp threshold; vs the operational baseline 40.1% it is +18.7pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (35.5%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-25

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 17–23 PT distinct sessions 182 with stages 107 camera / 38 starts / 57 successes, and that window's success latency n=130, median 864 ms / p95 19,483 ms, exactly as reported on 2026-10-24.

### Trailing 7 complete days — window 2026-10-18 → 2026-10-24 PT
Primary definition: 184 sessions → 105 camera opens → 41 optimize starts → 54 successes.
Conversions: sessions→camera 57.1% (105/184), camera→optimize-start 39.0% (41/105), start→success n/a (54 successes vs 41 starts — start stage still under-counted, but recovering: starts by version = v1.6 41 sessions, the only version emitting starts in this window; older versions still emit success without start). ao_tap: 46 sessions / 98 events.
Daily distinct sessions (PT): Oct 18: 28, 19: 39, 20: 54, 21: 18, 22: 12, 23: 13, 24: 20.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=136 latency-bearing events (of 142 success events), median 893 ms, p95 21,030 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 54 sessions (142 events)
- paywall_view: 44 sessions (50 events) — success→paywall 81.5%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 3 sessions (3 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6, Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 6.8% (3/44). Not exception (b) (3 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 42 / 48, paywall_plan_select 7 / 10, purchase_start 7 / 9, checkout_redirect 1 / 1, paywall_dismiss 26 / 30, purchase_restore 1 / 1, purchase_cancelled 2 / 4, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-25 (through ~17:22 PDT)
7 sessions → 5 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 71.4% (5/7, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 57.1% vs last reported 50.6% is +6.5pp — under the 20pp threshold; vs the operational baseline 40.1% it is +17.0pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (39.0%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Weekly run 2026-10-26 — window 2026-10-19 → 2026-10-25 PT (trailing 7 complete days)

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 18–24 PT distinct sessions 184 with stages 105 camera / 41 starts / 54 successes, success latency n=136, median 893 ms / p95 21,030 ms, and all supporting/revenue counts exactly as reported on 2026-10-25.

### Primary funnel
164 sessions → 96 camera opens → 41 optimize starts → 46 successes.
Conversions: sessions→camera 58.5% (96/164), camera→optimize-start 42.7% (41/96), start→success n/a (46 successes vs 41 starts — start stage still under-counted: starts by version = v1.6 41 sessions / 113 events, the only version emitting starts in this window; older versions still emit success without start). ao_tap: 39 sessions / 81 events.
Daily distinct sessions (PT): Oct 19: 39, 20: 54, 21: 18, 22: 12, 23: 13, 24: 20, 25: 8.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=120 latency-bearing events (of 120 success events), median 776 ms, p95 19,483 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 46 sessions (120 events)
- paywall_view: 36 sessions (39 events) — success→paywall 78.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 3 sessions (3 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6, Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 8.3% (3/36) vs revenue baseline 2.9% (2/69), +5.4pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 34 / 37, paywall_plan_select 6 / 7, purchase_start 6 / 6, checkout_redirect 1 / 1, paywall_dismiss 24 / 26, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-26 (through ~09:22 PDT)
4 sessions → 3 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 75.0% (3/4, partial day, small n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 1, purchase_start 1, paywall_dismiss 3, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 4 events.

### Verdict
Silent run. sessions→camera 58.5% vs last reported 50.6% is +7.9pp — under the 20pp threshold; vs the operational baseline 40.1% it is +18.4pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.7%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +5.4pp vs baseline — under threshold. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-26

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 18–24 PT distinct sessions 184 with stages 105 camera / 41 starts / 54 successes, and that window's success latency n=136, median 893 ms / p95 21,030 ms, exactly as reported on 2026-10-25; the trailing window below also matches this morning's weekly run 2026-10-26 figures exactly.

### Trailing 7 complete days — window 2026-10-19 → 2026-10-25 PT
Primary definition: 164 sessions → 96 camera opens → 41 optimize starts → 46 successes.
Conversions: sessions→camera 58.5% (96/164), camera→optimize-start 42.7% (41/96), start→success n/a (46 successes vs 41 starts — start stage still under-counted: starts by version = v1.6 41 sessions / 113 events, the only version emitting starts in this window; older versions still emit success without start). ao_tap: 39 sessions / 81 events.
Daily distinct sessions (PT): Oct 19: 39, 20: 54, 21: 18, 22: 12, 23: 13, 24: 20, 25: 8.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=120 latency-bearing events (of 120 success events), median 776 ms, p95 19,483 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 46 sessions (120 events)
- paywall_view: 36 sessions (39 events) — success→paywall 78.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 3 sessions (3 events; Oct 19 PT yearly/storekit v1.5, Oct 20 PT monthly/storekit v1.6, Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 8.3% (3/36). Not exception (b) (3 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 34 / 37, paywall_plan_select 6 / 7, purchase_start 6 / 6, checkout_redirect 1 / 1, paywall_dismiss 24 / 26, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-26 (through ~17:22 PDT)
14 sessions → 11 camera opens → 6 optimize starts → 6 successes. Conversions: sessions→camera 78.6% (11/14, partial day, small n). Revenue today: paywall_view 6 sessions, paywall_trigger 6, paywall_plan_select 1, purchase_start 1, paywall_dismiss 6, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 4 sessions / 9 events.

### Verdict
Silent run. sessions→camera 58.5% vs last reported 50.6% is +7.9pp — under the 20pp threshold; vs the operational baseline 40.1% it is +18.4pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.7%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-27

Method: all counts filtered app='photo-recipes' (SELECT only, SSH route). Validation: this run's queries reproduced the prior window exactly — Oct 19–25 PT distinct sessions 164 with stages 96 camera / 41 starts / 46 successes, and that window's success latency n=120, median 776 ms / p95 19,483 ms, exactly as reported on 2026-10-26.

### Trailing 7 complete days — window 2026-10-20 → 2026-10-26 PT
Primary definition: 149 sessions → 89 camera opens → 45 optimize starts → 47 successes.
Conversions: sessions→camera 59.7% (89/149), camera→optimize-start 50.6% (45/89), start→success n/a (47 successes vs 45 starts — start stage still under-counted: starts by version = v1.6 45 sessions / 127 events, the only version emitting starts in this window; older versions still emit success without start). ao_tap: 41 sessions / 92 events.
Daily distinct sessions (PT): Oct 20: 54, 21: 18, 22: 12, 23: 13, 24: 20, 25: 8, 26: 24.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=130 latency-bearing events (of 130 success events), median 799.5 ms, p95 21,030 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 47 sessions (130 events)
- paywall_view: 35 sessions (40 events) — success→paywall 74.5%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 2 sessions (2 events; Oct 20 PT monthly/storekit v1.6, Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 5.7% (2/35). Not exception (b) (2 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 33 / 38, paywall_plan_select 5 / 8, purchase_start 5 / 7, checkout_redirect 1 / 1, paywall_dismiss 30 / 33, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-27 (through ~17:22 PDT)
22 sessions → 18 camera opens → 12 optimize starts → 11 successes. Conversions: sessions→camera 81.8% (18/22, partial day, small n). Revenue today: paywall_view 11 sessions, paywall_trigger 12, paywall_plan_select 0, purchase_start 0, paywall_dismiss 9, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 8 sessions / 8 events.

### Verdict
Silent run. sessions→camera 59.7% vs last reported 50.6% is +9.1pp — under the 20pp threshold; vs the operational baseline 40.1% it is +19.6pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (50.6%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 2 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-28

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 20–26 PT distinct sessions 149 with stages 89 camera / 45 starts / 47 successes, and that window's success latency n=130, median 799.5 ms / p95 21,030 ms, exactly as reported on 2026-10-27.

### Trailing 7 complete days — window 2026-10-21 → 2026-10-27 PT
Primary definition: 139 sessions → 95 camera opens → 54 optimize starts → 55 successes.
Conversions: sessions→camera 68.3% (95/139), camera→optimize-start 56.8% (54/95), start→success n/a (55 successes vs 54 starts — start stage still marginally under-counted: starts by version = v1.6 54 sessions / 150 events, the only version emitting starts in this window; older versions still emit success without start). ao_tap: 46 sessions / 98 events.
Daily distinct sessions (PT): Oct 21: 18, 22: 12, 23: 13, 24: 20, 25: 8, 26: 24, 27: 44.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=151 latency-bearing events (of 151 success events), median 761 ms, p95 16,072 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 55 sessions (151 events)
- paywall_view: 42 sessions (49 events) — success→paywall 76.4%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 1 session (1 event; Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 2.4% (1/42). Not exception (b) (1 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 42 / 49, paywall_plan_select 3 / 5, purchase_start 3 / 5, checkout_redirect 0 / 0, paywall_dismiss 37 / 42, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-28 (through ~17:22 PDT)
12 sessions → 6 camera opens → 3 optimize starts → 3 successes. Conversions: sessions→camera 50.0% (6/12, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 5 events.

### Verdict
Silent run. sessions→camera 68.3% vs last reported 50.6% is +17.7pp — under the 20pp threshold; vs the operational baseline 40.1% it is +28.2pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (56.8%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-29

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 21–27 PT distinct sessions 139 with stages 95 camera / 54 starts / 55 successes, and that window's success latency n=151, median 761 ms / p95 16,072 ms, exactly as reported on 2026-10-28.

### Trailing 7 complete days — window 2026-10-22 → 2026-10-28 PT
Primary definition: 143 sessions → 91 camera opens → 52 optimize starts → 53 successes.
Conversions: sessions→camera 63.6% (91/143), camera→optimize-start 57.1% (52/91), start→success n/a (53 successes vs 52 starts — start stage still marginally under-counted: starts by version = v1.6 50 sessions / 139 events, v1.7 2 sessions / 5 events; older versions still emit success without start). ao_tap: 46 sessions / 94 events.
Daily distinct sessions (PT): Oct 22: 12, 23: 13, 24: 20, 25: 8, 26: 24, 27: 44, 28: 22.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=145 latency-bearing events (of 145 success events), median 932 ms, p95 12,088 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 53 sessions (145 events)
- paywall_view: 39 sessions (45 events) — success→paywall 73.6%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 1 session (1 event; Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 2.6% (1/39). Not exception (b) (1 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 39 / 45, paywall_plan_select 3 / 5, purchase_start 3 / 5, checkout_redirect 0 / 0, paywall_dismiss 34 / 38, purchase_restore 1 / 2, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-29 (through ~17:22 PDT)
15 sessions → 10 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 66.7% (10/15, partial day, small n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 0, purchase_start 0, paywall_dismiss 2, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 63.6% vs last reported 50.6% is +13.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +23.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (57.1%) reflects the known, already-reported instrumentation break and its continuing recovery (v1.7 starts now appearing alongside v1.6), not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-30

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 22–28 PT distinct sessions 143 with stages 91 camera / 52 starts / 53 successes, and that window's success latency n=145, median 932 ms / p95 12,088 ms, exactly as reported on 2026-10-29.

### Trailing 7 complete days — window 2026-10-23 → 2026-10-29 PT
Primary definition: 148 sessions → 92 camera opens → 49 optimize starts → 50 successes.
Conversions: sessions→camera 62.2% (92/148), camera→optimize-start 53.3% (49/92), start→success n/a (50 successes vs 49 starts — start stage still marginally under-counted: starts by version = v1.6 46 sessions / 121 events, v1.7 2 sessions / 5 events, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 42 sessions / 85 events.
Daily distinct sessions (PT): Oct 23: 13, 24: 20, 25: 8, 26: 24, 27: 44, 28: 22, 29: 17.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=129 latency-bearing events (of 129 success events), median 877 ms, p95 16,072 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 50 sessions (129 events)
- paywall_view: 41 sessions (46 events) — success→paywall 82.0%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 1 session (1 event; Oct 23 PT yearly/storekit v1.6) — paywall_view→purchase_success 2.4% (1/41). Not exception (b) (1 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 41 / 46, paywall_plan_select 3 / 5, purchase_start 3 / 5, checkout_redirect 0 / 0, paywall_dismiss 35 / 38, purchase_restore 1 / 2, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-30 (through ~17:22 PDT)
14 sessions → 8 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 57.1% (8/14, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 2 events.

### Verdict
Silent run. sessions→camera 62.2% vs last reported 50.6% is +11.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +22.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (53.3%) reflects the known, already-reported instrumentation break and its continuing recovery (v1.7 starts appearing alongside v1.6), not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-10-31

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 23–29 PT distinct sessions 148 with stages 92 camera / 49 starts / 50 successes, and that window's success latency n=129, median 877 ms / p95 16,072 ms, exactly as reported on 2026-10-30.

### Trailing 7 complete days — window 2026-10-24 → 2026-10-30 PT
Primary definition: 154 sessions → 95 camera opens → 45 optimize starts → 46 successes.
Conversions: sessions→camera 61.7% (95/154), camera→optimize-start 47.4% (45/95), start→success n/a (46 successes vs 45 starts — start stage still marginally under-counted: starts by version = v1.6 42 sessions / 101 events, v1.7 2 sessions / 5 events, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 39 sessions / 73 events.
Daily distinct sessions (PT): Oct 24: 20, 25: 8, 26: 24, 27: 44, 28: 22, 29: 17, 30: 19.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=109 latency-bearing events (of 109 success events), median 876 ms, p95 16,072 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 46 sessions (109 events)
- paywall_view: 36 sessions (41 events) — success→paywall 78.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/36). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 37 / 42, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 31 / 34, purchase_restore 1 / 2, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-10-31 (through ~17:22 PDT)
9 sessions → 6 camera opens → 4 optimize starts → 5 successes. Conversions: sessions→camera 66.7% (6/9, partial day, small n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 1, purchase_start 1, paywall_dismiss 3, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 5 sessions / 14 events.

### Verdict
Silent run. sessions→camera 61.7% vs last reported 50.6% is +11.1pp — under the 20pp threshold; vs the operational baseline 40.1% it is +21.6pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (47.4%) reflects the known, already-reported instrumentation break and its continuing recovery (v1.7 starts appearing alongside v1.6), not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-01

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 24–30 PT distinct sessions 154 with stages 95 camera / 45 starts / 46 successes, and that window's success latency n=109, median 876 ms / p95 16,072 ms, exactly as reported on 2026-10-31.

### Trailing 7 complete days — window 2026-10-25 → 2026-10-31 PT
Primary definition: 143 sessions → 90 camera opens → 44 optimize starts → 44 successes.
Conversions: sessions→camera 62.9% (90/143), camera→optimize-start 48.9% (44/90), start→success n/a (44 successes vs 44 starts — independent stage counts, not a same-session chain; starts by version = v1.6 40 sessions / 93 events, v1.7 3 sessions / 6 events, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 37 sessions / 71 events.
Daily distinct sessions (PT): Oct 25: 8, 26: 24, 27: 44, 28: 22, 29: 17, 30: 19, 31: 9.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=100 latency-bearing events (of 100 success events), median 873.5 ms, p95 12,281 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 44 sessions (100 events)
- paywall_view: 37 sessions (43 events) — success→paywall 84.1%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/37). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 38 / 44, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 32 / 37, purchase_restore 1 / 2, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-01 (through ~17:22 PST)
13 sessions → 10 camera opens → 8 optimize starts → 8 successes. Conversions: sessions→camera 76.9% (10/13, partial day, small n). Revenue today: paywall_view 6 sessions, paywall_trigger 6, paywall_plan_select 2, purchase_start 2, paywall_dismiss 6, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 8 sessions / 22 events.

### Verdict
Silent run. sessions→camera 62.9% vs last reported 50.6% is +12.3pp — under the 20pp threshold; vs the operational baseline 40.1% it is +22.8pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (48.9%) reflects the known, already-reported instrumentation break and its continuing recovery (v1.7 starts appearing alongside v1.6), not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Weekly run 2026-11-02 — window 2026-10-26 → 2026-11-01 PT (trailing 7 complete days)

Method: all counts filtered app='photo-recipes' (SELECT only, SSH route per TOOLS.md). Validation: this run's queries reproduced the prior window exactly — Oct 25–31 PT distinct sessions 143 with stages 90 camera / 44 starts / 44 successes, and that window's success latency n=100, median 873.5 ms / p95 12,281 ms, exactly as reported on 2026-11-01. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 26 00:00 PDT → Nov 2 00:00 PST).

### Primary funnel
151 sessions → 97 camera opens → 51 optimize starts → 51 successes.
Conversions: sessions→camera 64.2% (97/151), camera→optimize-start 52.6% (51/97), start→success n/a (51 successes vs 51 starts — independent stage counts, not a same-session chain; starts by version = v1.6 47 sessions / 116 events, v1.7 3 / 6, v1.2 1 / 2; older versions still emit success without start). ao_tap: 44 sessions / 92 events.
Daily distinct sessions (PT): Oct 26: 24, 27: 44, 28: 22, 29: 17, 30: 19, 31: 9, Nov 1: 16.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=122 latency-bearing events (of 122 success events), median 831 ms, p95 12,281 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 51 sessions (122 events)
- paywall_view: 43 sessions (52 events) — success→paywall 84.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/43). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 44 / 53, paywall_plan_select 4 / 9, purchase_start 4 / 9, checkout_redirect 0 / 0, paywall_dismiss 38 / 46, purchase_restore 1 / 2, purchase_cancelled 2 / 5, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-02 (through ~09:22 PST)
11 sessions → 9 camera opens → 6 optimize starts → 5 successes. Conversions: sessions→camera 81.8% (9/11, partial day, small n). Revenue today: paywall_view 5 sessions, paywall_trigger 5, paywall_plan_select 0, purchase_start 0, paywall_dismiss 5, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 8 sessions / 12 events.

### Verdict
Silent run. sessions→camera 64.2% vs last reported 50.6% is +13.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +24.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (52.6%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success 0.0% vs revenue baseline 2.9% is −2.9pp — under threshold. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-02

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 25–31 PT distinct sessions 143 with stages 90 camera / 44 starts / 44 successes, and that window's success latency n=100, median 873.5 ms / p95 12,281 ms, exactly as reported on 2026-11-01; the trailing window below also matches this morning's weekly run 2026-11-02 figures exactly. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 26 00:00 PDT → Nov 2 00:00 PST).

### Trailing 7 complete days — window 2026-10-26 → 2026-11-01 PT
Primary definition: 151 sessions → 97 camera opens → 51 optimize starts → 51 successes.
Conversions: sessions→camera 64.2% (97/151), camera→optimize-start 52.6% (51/97), start→success n/a (51 successes vs 51 starts — independent stage counts, not a same-session chain; starts by version = v1.6 47 sessions / 116 events, v1.7 3 sessions / 6 events, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 44 sessions / 92 events.
Daily distinct sessions (PT): Oct 26: 24, 27: 44, 28: 22, 29: 17, 30: 19, 31: 9, Nov 1: 16.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=122 latency-bearing events (of 122 success events), median 831 ms, p95 12,281 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 51 sessions (122 events)
- paywall_view: 43 sessions (52 events) — success→paywall 84.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/43). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 44 / 53, paywall_plan_select 4 / 9, purchase_start 4 / 9, checkout_redirect 0 / 0, paywall_dismiss 38 / 46, purchase_restore 1 / 2, purchase_cancelled 2 / 5, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-02 (through ~17:22 PST)
18 sessions → 13 camera opens → 8 optimize starts → 7 successes. Conversions: sessions→camera 72.2% (13/18, partial day, small n). Revenue today: paywall_view 7 sessions, paywall_trigger 7, paywall_plan_select 0, purchase_start 0, paywall_dismiss 7, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 10 sessions / 15 events.

### Verdict
Silent run. sessions→camera 64.2% vs last reported 50.6% is +13.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +24.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (52.6%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-03

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 26–Nov 1 PT distinct sessions 151 with stages 97 camera / 51 starts / 51 successes, and that window's success latency n=122, median 831 ms / p95 12,281 ms, exactly as reported on 2026-11-02. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 27 00:00 PDT → Nov 3 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-10-27 → 2026-11-02 PT
Primary definition: 161 sessions → 103 camera opens → 52 optimize starts → 51 successes.
Conversions: sessions→camera 64.0% (103/161), camera→optimize-start 50.5% (52/103), start→success n/a (51 successes vs 52 starts — independent stage counts, not a same-session chain; starts by version = v1.6 48 sessions / 112 events, v1.7 3 sessions / 6 events, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 48 sessions / 93 events.
Daily distinct sessions (PT): Oct 27: 44, 28: 22, 29: 17, 30: 19, 31: 9, Nov 1: 16, 2: 34.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=117 latency-bearing events (of 117 success events), median 782 ms, p95 14,083 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 51 sessions (117 events)
- paywall_view: 43 sessions (53 events) — success→paywall 84.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/43). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 44 / 54, paywall_plan_select 3 / 6, purchase_start 3 / 6, checkout_redirect 0 / 0, paywall_dismiss 37 / 47, purchase_restore 1 / 2, purchase_cancelled 2 / 5, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-03 (through ~17:22 PST)
40 sessions → 27 camera opens → 13 optimize starts → 13 successes. Conversions: sessions→camera 67.5% (27/40, partial day). Revenue today: paywall_view 11 sessions, paywall_trigger 11, paywall_plan_select 2, purchase_start 2, paywall_dismiss 8, purchase_cancelled 2, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 9 sessions / 12 events.

### Verdict
Silent run. sessions→camera 64.0% vs last reported 50.6% is +13.4pp — under the 20pp threshold; vs the operational baseline 40.1% it is +23.9pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (50.5%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-04

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 27–Nov 2 PT distinct sessions 161 with stages 103 camera / 52 starts / 51 successes, and that window's success latency n=117, median 782 ms / p95 14,083 ms, exactly as reported on 2026-11-03. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 28 00:00 PDT → Nov 4 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-10-28 → 2026-11-03 PT
Primary definition: 164 sessions → 107 camera opens → 50 optimize starts → 50 successes.
Conversions: sessions→camera 65.2% (107/164), camera→optimize-start 46.7% (50/107), start→success n/a (50 successes vs 50 starts — independent stage counts, not a same-session chain; starts by version = v1.6 46 sessions / 97 events, v1.7 3 sessions / 6 events, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 45 sessions / 85 events.
Daily distinct sessions (PT): Oct 28: 22, 29: 17, 30: 19, 31: 9, Nov 1: 16, 2: 34, 3: 47.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=102 latency-bearing events (of 102 success events), median 781 ms, p95 13,356 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 50 sessions (102 events)
- paywall_view: 42 sessions (52 events) — success→paywall 84.0%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/42). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 42 / 52, paywall_plan_select 5 / 8, purchase_start 5 / 8, checkout_redirect 0 / 0, paywall_dismiss 36 / 46, purchase_restore 1 / 2, purchase_cancelled 4 / 7, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-04 (through ~17:22 PST)
12 sessions → 10 camera opens → 1 optimize start → 2 successes. Conversions: sessions→camera 83.3% (10/12, partial day, small n). Revenue today: paywall_view 4 sessions, paywall_trigger 4, paywall_plan_select 1, purchase_start 1, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 4 sessions / 10 events.

### Verdict
Silent run. sessions→camera 65.2% vs last reported 50.6% is +14.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +25.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (46.7%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-05

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 28–Nov 3 PT distinct sessions 164 with stages 107 camera / 50 starts / 50 successes, and that window's success latency n=102, median 781 ms / p95 13,356 ms, exactly as reported on 2026-11-04. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 29 00:00 PDT → Nov 5 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-10-29 → 2026-11-04 PT
Primary definition: 157 sessions → 107 camera opens → 45 optimize starts → 46 successes.
Conversions: sessions→camera 68.2% (107/157), camera→optimize-start 42.1% (45/107), start→success n/a (46 successes vs 45 starts — independent stage counts, not a same-session chain; starts by version = v1.6 43 sessions / 88 events, v1.7 1 session / 1 event, v1.2 1 session / 2 events; older versions still emit success without start). ao_tap: 43 sessions / 84 events.
Daily distinct sessions (PT): Oct 29: 17, 30: 19, 31: 9, Nov 1: 16, 2: 34, 3: 47, 4: 15.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=93 latency-bearing events (of 93 success events), median 671 ms, p95 14,083 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 46 sessions (93 events)
- paywall_view: 42 sessions (53 events) — success→paywall 91.3%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/42). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 42 / 53, paywall_plan_select 6 / 11, purchase_start 6 / 11, checkout_redirect 0 / 0, paywall_dismiss 34 / 44, purchase_restore 0 / 0, purchase_cancelled 4 / 7, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-05 (through ~17:22 PST)
7 sessions → 5 camera opens → 3 optimize starts → 3 successes. Conversions: sessions→camera 71.4% (5/7, partial day, small n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 0, purchase_start 0, paywall_dismiss 3, purchase_restore 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 14 events.

### Verdict
Silent run. sessions→camera 68.2% vs last reported 50.6% is +17.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +28.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.1%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-06

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 29–Nov 4 PT distinct sessions 157 with stages 107 camera / 45 starts / 46 successes, and that window's success latency n=93, median 671 ms / p95 14,083 ms, exactly as reported on 2026-11-05. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 30 00:00 PDT → Nov 6 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-10-30 → 2026-11-05 PT
Primary definition: 150 sessions → 103 camera opens → 46 optimize starts → 47 successes.
Conversions: sessions→camera 68.7% (103/150), camera→optimize-start 44.7% (46/103), start→success n/a (47 successes vs 46 starts — independent stage counts, not a same-session chain; starts by version = v1.6 44 sessions / 95 events, v1.7 2 sessions / 5 events; older versions still emit success without start). ao_tap: 45 sessions / 97 events.
Daily distinct sessions (PT): Oct 30: 19, 31: 9, Nov 1: 16, 2: 34, 3: 47, 4: 15, 5: 10.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=96 latency-bearing events (of 96 success events), median 667.5 ms, p95 14,083 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 47 sessions (96 events)
- paywall_view: 42 sessions (55 events) — success→paywall 89.4%
- trial_start: 0 sessions, 0 events — still ZERO rows all-time for app='photo-recipes'. Not exception (a).
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/42). Not exception (b) (0 < 5). All-time ProTune purchase_success = 6 rows / 6 sessions.
Supporting (distinct sessions / events): paywall_trigger 42 / 56, paywall_plan_select 6 / 11, purchase_start 6 / 11, checkout_redirect 0 / 0, paywall_dismiss 35 / 47, purchase_restore 1 / 1, purchase_cancelled 4 / 7, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-06 (through ~17:22 PST)
8 sessions → 2 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 25.0% (2/8, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, purchase_restore 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 68.7% vs last reported 50.6% is +18.1pp — under the 20pp threshold; vs the operational baseline 40.1% it is +28.6pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (44.7%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Neither one-time exception fired (trial_start still 0 all-time; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-07

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 30–Nov 5 PT distinct sessions 150 with stages 103 camera / 46 starts / 47 successes, and that window's success latency n=96, median 667.5 ms / p95 14,083 ms, exactly as reported on 2026-11-06. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Oct 31 00:00 PDT → Nov 7 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-10-31 → 2026-11-06 PT
Primary definition: 147 sessions → 97 camera opens → 47 optimize starts → 48 successes.
Conversions: sessions→camera 66.0% (97/147), camera→optimize-start 48.5% (47/97), start→success n/a (48 successes vs 47 starts — independent stage counts, not a same-session chain; starts by version = v1.6 45 sessions / 95 events, v1.7 2 sessions / 5 events; older versions still emit success without start). ao_tap: 45 sessions / 96 events.
Daily distinct sessions (PT): Oct 31: 9, Nov 1: 16, 2: 34, 3: 47, 4: 15, 5: 10, 6: 16.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=96 latency-bearing events (of 96 success events), median 667.5 ms, p95 14,083 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 48 sessions (96 events)
- paywall_view: 44 sessions (58 events) — success→paywall 91.7%
- trial_start: 0 sessions, 0 events in this trailing window — see Today below for the first-ever trial_start rows, recorded 2026-11-07 PT, outside this window.
- purchase_success: 0 sessions (0 events) in this trailing window — paywall_view→purchase_success 0.0% (0/44). Not exception (b) for the trailing window (0 < 5).
Supporting (distinct sessions / events): paywall_trigger 43 / 57, paywall_plan_select 6 / 11, purchase_start 6 / 11, checkout_redirect 0 / 0, paywall_dismiss 36 / 48, purchase_restore 1 / 1, purchase_cancelled 4 / 7, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-07 (through ~17:22 PST)
16 sessions → 6 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 37.5% (6/16, partial day, small n). Revenue today: paywall_view 4 sessions, paywall_trigger 2, paywall_plan_select 2, purchase_start 2, paywall_dismiss 0, purchase_restore 0, checkout_redirect 2, trial_start 2, purchase_success 2. ao_tap 0 sessions / 0 events.
FIRST-EVER trial_start: 2 distinct sessions / 5 events today, both web, plan yearly, source stripe (sessions ea3d9a58-683b-470d-9b4d-aaf156bc600d and d4d41030-b213-4a0e-9971-234021209903, first at 2026-11-07 15:02:40 UTC). These are also the first stripe-source purchase_success rows in telemetry: purchase_success today is 2 sessions / 5 events, both web yearly/stripe — the repeated events per session are duplicate success-page emissions, so the distinct-session count (2) is the meaningful figure. All-time ProTune totals are now trial_start 5 events / 2 sessions and purchase_success 11 events / 8 sessions (was 6 events / 6 sessions, all iOS/storekit, before today). Stripe remains the web revenue ledger of record; telemetry alone does not confirm distinct paid orders.

### Verdict
Silent on the trailing-window speaking rule, with the today finding flagged for the next window. sessions→camera 66.0% vs last reported 50.6% is +15.4pp — under the 20pp threshold; vs the operational baseline 40.1% it is +25.9pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (48.5%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Neither trailing-window one-time exception fired (trailing trial_start 0; trailing purchase_success sessions 0 < 5) — but today's first-ever trial_start (2 sessions, web/stripe) falls in tomorrow's trailing window, where it will be the first non-zero trial_start week reading. Figures recorded; last reported figures unchanged for the trailing comparison.
## Daily run 2026-11-08

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 31–Nov 6 PT distinct sessions 147 with stages 97 camera / 47 starts / 48 successes, and that window's success latency n=96, median 667.5 ms / p95 14,083 ms, exactly as reported on 2026-11-07. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 1 00:00 PDT → Nov 8 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-01 → 2026-11-07 PT
Primary definition: 164 sessions → 101 camera opens → 46 optimize starts → 46 successes.
Conversions: sessions→camera 61.6% (101/164), camera→optimize-start 45.5% (46/101), start→success n/a (46 successes vs 46 starts — independent stage counts, not a same-session chain; starts by version = v1.6 45 sessions / 89 events, v1.7 1 session / 4 events; older versions still emit success without start). ao_tap: 41 sessions / 85 events.
Daily distinct sessions (PT): Nov 1: 16, 2: 34, 3: 47, 4: 15, 5: 10, 6: 16, 7: 27. (Daily counts sum to 165 vs 164 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=88 latency-bearing events (of 88 success events), median 625.5 ms, p95 13,356 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 46 sessions (88 events)
- paywall_view: 46 sessions (62 events) — success→paywall 100.0%
- trial_start: 2 sessions (5 events) — FIRST non-zero trailing-7 reading: both Nov 7 PT, yearly/stripe/web, sessions ea3d9a58-683b-470d-9b4d-aaf156bc600d and d4d41030-b213-4a0e-9971-234021209903 — the first-ever trial_start rows, first seen in yesterday's today-so-far reading. One-time exception (a) fires.
- purchase_success: 2 sessions (5 events; both Nov 7 PT yearly/stripe/web — the same two sessions as the trials; the 5 events are duplicate success-page emissions, distinct sessions = 2) — paywall_view→purchase_success 4.3% (2/46). Not exception (b) (2 < 5). All-time ProTune purchase_success = 12 events / 9 sessions at run time (the 9th is today's Nov 8 iOS purchase, outside this window — see below).
Supporting (distinct sessions / events): paywall_trigger 42 / 54, paywall_plan_select 7 / 16, purchase_start 7 / 13, checkout_redirect 2 / 3, paywall_dismiss 33 / 43, purchase_restore 1 / 1, purchase_cancelled 4 / 7, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-08 (through ~17:22 PST)
28 sessions → 9 camera opens → 4 optimize starts → 3 successes. Conversions: sessions→camera 32.1% (9/28, partial day). Revenue today: paywall_view 4 sessions, paywall_trigger 3, paywall_plan_select 1, purchase_start 1, paywall_dismiss 2, checkout_redirect 0, trial_start 0, purchase_success 1 (monthly/storekit, v1.6, iOS, session 68741338-B2D8-4792-BBA2-F66EB3C02810). ao_tap 4 sessions / 17 events.

### Verdict
SPEAK under one-time exception (a): first non-zero trial_start trailing-7 reading (2 sessions, both Nov 7 web Stripe yearly trials). sessions→camera 61.6% vs last reported 50.6% is +11.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +21.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (45.5%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success 4.3% vs revenue baseline 2.9% is +1.4pp — under threshold. Exception (b) does not fire (trailing-7 purchase_success sessions 2 < 5). Last reported figures update to this run: sessions→camera 61.6% (101/164, Nov 1–7 PT), trial_start 2 sessions, purchase_success 2 sessions.
## Weekly run 2026-11-09 — window 2026-11-02 → 2026-11-08 PT (trailing 7 complete days)

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Oct 26–Nov 1 PT distinct sessions 151 with stages 97 camera / 51 starts / 51 successes, and that window's success latency n=122, median 831 ms / p95 12,281 ms, exactly as reported on 2026-11-02. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 2 00:00 PST → Nov 9 00:00 PST), with DST-aware PT dates for daily grouping.

### Primary funnel
186 sessions → 101 camera opens → 43 optimize starts → 42 successes.
Conversions: sessions→camera 54.3% (101/186), camera→optimize-start 42.6% (43/101), start→success n/a (42 successes vs 43 starts — independent stage counts, not a same-session chain; starts by version = v1.6 41 sessions / 87 events, v1.7 1 session / 4 events, NULL 1 session / 1 event; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 37 sessions / 80 events.
Daily distinct sessions (PT): Nov 2: 34, 3: 47, 4: 15, 5: 10, 6: 16, 7: 27, 8: 38. (Daily counts sum to 187 vs 186 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=86 latency-bearing events (of 87 success events), median 672.5 ms, p95 9,421 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 42 sessions (87 events)
- paywall_view: 45 sessions (59 events) — success→paywall 107.1% (artifact of extra paywall entry points, as before)
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 6.7% (3/45) vs revenue baseline 2.9% (2/69), +3.8pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 40 / 50, paywall_plan_select 6 / 12, purchase_start 6 / 9, checkout_redirect 2 / 3, paywall_dismiss 29 / 36, purchase_restore 1 / 1, purchase_cancelled 2 / 2, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-09 (through ~09:22 PST)
9 sessions → 8 camera opens → 4 optimize starts → 4 successes. Conversions: sessions→camera 88.9% (8/9, partial day, small n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 0, purchase_start 0, paywall_dismiss 3, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 4 sessions / 15 events.

### Verdict
Silent run. sessions→camera 54.3% vs last reported 61.6% (Nov 1–7) is −7.3pp — under the 20pp threshold; vs the operational baseline 40.1% it is +14.2pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.6%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (43 vs 42), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.8pp vs baseline, +2.4pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-09

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 1–7 PT distinct sessions 164 with stages 101 camera / 46 starts / 46 successes, and that window's success latency n=88, median 625.5 ms / p95 13,356 ms, exactly as reported on 2026-11-08; the trailing window below also matches this morning's weekly run 2026-11-09 figures exactly. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 2 00:00 PST → Nov 9 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-02 → 2026-11-08 PT
Primary definition: 186 sessions → 101 camera opens → 43 optimize starts → 42 successes.
Conversions: sessions→camera 54.3% (101/186), camera→optimize-start 42.6% (43/101), start→success n/a (42 successes vs 43 starts — independent stage counts, not a same-session chain; starts by version = v1.6 41 sessions / 87 events, v1.7 1 session / 4 events, NULL 1 session / 1 event; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 37 sessions / 80 events.
Daily distinct sessions (PT): Nov 2: 34, 3: 47, 4: 15, 5: 10, 6: 16, 7: 27, 8: 38. (Daily counts sum to 187 vs 186 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=86 latency-bearing events (of 87 success events), median 672.5 ms, p95 9,421 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 42 sessions (87 events)
- paywall_view: 45 sessions (59 events) — success→paywall 107.1% (artifact of extra paywall entry points, as before)
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 6.7% (3/45) vs revenue baseline 2.9% (2/69), +3.8pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 40 / 50, paywall_plan_select 6 / 12, purchase_start 6 / 9, checkout_redirect 2 / 3, paywall_dismiss 29 / 36, purchase_restore 1 / 1, purchase_cancelled 2 / 2, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-09 (through ~17:22 PST)
12 sessions → 10 camera opens → 5 optimize starts → 5 successes. Conversions: sessions→camera 83.3% (10/12, partial day, small n). Revenue today: paywall_view 4 sessions, paywall_trigger 4, paywall_plan_select 0, purchase_start 0, paywall_dismiss 4, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 5 sessions / 17 events.

### Verdict
Silent run. sessions→camera 54.3% vs last reported 61.6% (Nov 1–7) is −7.3pp — under the 20pp threshold; vs the operational baseline 40.1% it is +14.2pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.6%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (43 vs 42), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.8pp vs baseline, +2.4pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-10

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 2–8 PT distinct sessions 186 with stages 101 camera / 43 starts / 42 successes, and that window's success latency n=86, median 672.5 ms / p95 9,421 ms, exactly as reported on 2026-11-09. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 3 00:00 PST → Nov 10 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-03 → 2026-11-09 PT
Primary definition: 170 sessions → 89 camera opens → 38 optimize starts → 38 successes.
Conversions: sessions→camera 52.4% (89/170), camera→optimize-start 42.7% (38/89), start→success n/a (38 successes vs 38 starts — independent stage counts, not a same-session chain; starts by version = v1.6 35 sessions / 97 events, v1.7 1 session / 4 events, NULL 2 sessions / 3 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now at parity). ao_tap: 31 sessions / 88 events.
Daily distinct sessions (PT): Nov 3: 47, 4: 15, 5: 10, 6: 16, 7: 27, 8: 38, 9: 18. (Daily counts sum to 171 vs 170 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=97 latency-bearing events (of 100 success events), median 681 ms, p95 8,001 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 38 sessions (100 events)
- paywall_view: 38 sessions (52 events) — success→paywall 100.0%
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 7.9% (3/38) vs revenue baseline 2.9% (2/69), +5.0pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 33 / 43, paywall_plan_select 6 / 12, purchase_start 6 / 9, checkout_redirect 2 / 3, paywall_dismiss 23 / 30, purchase_restore 1 / 1, purchase_cancelled 2 / 2, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-10 (through ~17:22 PST)
15 sessions → 8 camera opens → 4 optimize starts → 4 successes. Conversions: sessions→camera 53.3% (8/15, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_dismiss 2, paywall_plan_select 0, purchase_start 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 9 events.

### Verdict
Silent run. sessions→camera 52.4% vs last reported 61.6% (Nov 1–7) is −9.2pp — under the 20pp threshold; vs the operational baseline 40.1% it is +12.3pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.7%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now at parity (38 vs 38), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +5.0pp vs baseline, +3.6pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-11

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 3–9 PT distinct sessions 170 with stages 89 camera / 38 starts / 38 successes, and that window's success latency n=97, median 681 ms / p95 8,001 ms, exactly as reported on 2026-11-10. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 4 00:00 PST → Nov 11 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-04 → 2026-11-10 PT
Primary definition: 143 sessions → 65 camera opens → 26 optimize starts → 26 successes.
Conversions: sessions→camera 45.5% (65/143), camera→optimize-start 40.0% (26/65), start→success n/a (26 successes vs 26 starts — independent stage counts, not a same-session chain; starts by version = v1.6 23 sessions / 85 events, v1.7 1 session / 4 events, NULL 2 sessions / 3 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now at parity). ao_tap: 23 sessions / 81 events.
Daily distinct sessions (PT): Nov 4: 15, 5: 10, 6: 16, 7: 27, 8: 38, 9: 18, 10: 20. (Daily counts sum to 144 vs 143 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=86 latency-bearing events (of 89 success events), median 697.5 ms, p95 5,843 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 26 sessions (89 events)
- paywall_view: 26 sessions (39 events) — success→paywall 100.0%
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 11.5% (3/26) vs revenue baseline 2.9% (2/69), +8.6pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 21 / 30, paywall_plan_select 4 / 10, purchase_start 4 / 7, checkout_redirect 2 / 3, paywall_dismiss 14 / 20, purchase_restore 1 / 1, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-11 (through ~17:22 PST)
10 sessions → 3 camera opens → 2 optimize starts → 1 success. Conversions: sessions→camera 30.0% (3/10, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 3 events.

### Verdict
Silent run. sessions→camera 45.5% vs last reported 61.6% (Nov 1–7) is −16.1pp — under the 20pp threshold; vs the operational baseline 40.1% it is +5.4pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (40.0%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now at parity (26 vs 26), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +8.6pp vs baseline, +7.2pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-12

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 4–10 PT distinct sessions 143 with stages 65 camera / 26 starts / 26 successes, and that window's success latency n=86, median 697.5 ms / p95 5,843 ms, exactly as reported on 2026-11-11. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 5 00:00 PST → Nov 12 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-05 → 2026-11-11 PT
Primary definition: 139 sessions → 58 camera opens → 27 optimize starts → 25 successes.
Conversions: sessions→camera 41.7% (58/139), camera→optimize-start 46.6% (27/58), start→success n/a (25 successes vs 27 starts — independent stage counts, not a same-session chain; starts by version = v1.6 24 sessions / 88 events, v1.7 1 session / 4 events, NULL 2 sessions / 3 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 20 sessions / 74 events.
Daily distinct sessions (PT): Nov 5: 10, 6: 16, 7: 27, 8: 38, 9: 18, 10: 20, 11: 11. (Daily counts sum to 140 vs 139 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=84 latency-bearing events (of 87 success events), median 671 ms, p95 5,843 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 25 sessions (87 events)
- paywall_view: 23 sessions (35 events) — success→paywall 92.0%
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 13.0% (3/23) vs revenue baseline 2.9% (2/69), +10.1pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 18 / 26, paywall_plan_select 3 / 7, purchase_start 3 / 4, checkout_redirect 2 / 3, paywall_dismiss 13 / 19, purchase_restore 1 / 1, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-12 (through ~17:22 PST)
5 sessions → 2 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 40.0% (2/5, partial day, small n). Revenue today: no paywall or revenue events so far (paywall_view 0, trial_start 0, purchase_success 0). ao_tap 1 session / 2 events.

### Verdict
Silent run. sessions→camera 41.7% vs last reported 61.6% (Nov 1–7) is −19.9pp — just under the 20pp threshold; vs the operational baseline 40.1% it is +1.6pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (46.6%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (27 vs 25), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +10.1pp vs baseline, +8.7pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-13

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 5–11 PT distinct sessions 139 with stages 58 camera / 27 starts / 25 successes, and that window's success latency n=84, median 671 ms / p95 5,843 ms, exactly as reported on 2026-11-12. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 6 00:00 PST → Nov 13 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-06 → 2026-11-12 PT
Primary definition: 136 sessions → 53 camera opens → 25 optimize starts → 23 successes.
Conversions: sessions→camera 39.0% (53/136), camera→optimize-start 47.2% (25/53), start→success n/a (23 successes vs 25 starts — independent stage counts, not a same-session chain; starts by version = v1.6 23 sessions / 82 events, NULL 2 sessions / 3 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 18 sessions / 62 events.
Daily distinct sessions (PT): Nov 6: 16, 7: 27, 8: 38, 9: 18, 10: 20, 11: 11, 12: 7. (Daily counts sum to 137 vs 136 distinct sessions — one session spans a PT midnight.)
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=80 latency-bearing events (of 83 success events), median 639 ms, p95 5,436 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 23 sessions (83 events)
- paywall_view: 20 sessions (30 events) — success→paywall 87.0%
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 15.0% (3/20) vs revenue baseline 2.9% (2/69), +12.1pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 15 / 20, paywall_plan_select 3 / 7, purchase_start 3 / 4, checkout_redirect 2 / 3, paywall_dismiss 10 / 14, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-13 (through ~17:22 PST)
3 sessions → 3 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera 100.0% (3/3, partial day, tiny n). Revenue today: no paywall or revenue events so far (paywall_view 0, trial_start 0, purchase_success 0). ao_tap 0 sessions.

### Verdict
Silent run. sessions→camera 39.0% vs last reported 61.6% (Nov 1–7) is −22.6pp — past the 20pp mark on that comparison, but vs the operational baseline 40.1% it is −1.1pp, and the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures. camera→optimize-start (47.2%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (25 vs 23), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +12.1pp vs baseline, +3.5pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-14

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 6–12 PT distinct sessions 136 with stages 53 camera / 25 starts / 23 successes, and that window's success latency n=80, median 639 ms / p95 5,436 ms, exactly as reported on 2026-11-13. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 7 00:00 PST → Nov 14 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-07 → 2026-11-13 PT
Primary definition: 130 sessions → 56 camera opens → 28 optimize starts → 26 successes.
Conversions: sessions→camera 43.1% (56/130), camera→optimize-start 50.0% (28/56), start→success n/a (26 successes vs 28 starts — independent stage counts, not a same-session chain; starts by version = v1.6 25 sessions / 89 events, v1.7 1 session / 1 event, NULL 2 sessions / 3 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 20 sessions / 66 events.
Daily distinct sessions (PT): Nov 7: 27, 8: 38, 9: 18, 10: 20, 11: 11, 12: 7, 13: 9.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=88 latency-bearing events (of 91 success events), median 671 ms, p95 5,843 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 26 sessions (91 events)
- paywall_view: 22 sessions (33 events) — success→paywall 84.6%
- trial_start: 2 sessions (5 events) — same two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08 (ea3d9a58-683b-470d-9b4d-aaf156bc600d, d4d41030-b213-4a0e-9971-234021209903); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 3 sessions (6 events; Nov 7 PT ×2 yearly/stripe/web — the same two trial sessions, duplicate success-page emissions — plus Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 13.6% (3/22) vs revenue baseline 2.9% (2/69), +10.7pp. Not exception (b) (3 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 18 / 26, paywall_plan_select 4 / 10, purchase_start 4 / 7, checkout_redirect 2 / 3, paywall_dismiss 13 / 19, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-14 (through ~17:22 PST)
5 sessions → 5 camera opens → 3 optimize starts → 3 successes. Conversions: sessions→camera 100.0% (5/5, partial day, tiny n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 0, purchase_start 0, paywall_dismiss 3, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 12 events.

### Verdict
Silent run. sessions→camera 43.1% vs last reported 61.6% (Nov 1–7) is −18.5pp — under the 20pp threshold; vs the operational baseline 40.1% it is +3.0pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (50.0%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (28 vs 26), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +10.7pp vs baseline, +9.3pp vs last reported — under threshold. Neither one-time exception fires anew (trial_start 2 sessions are the same two already reported 2026-11-08; trailing-7 purchase_success sessions 3 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-15

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 7–13 PT distinct sessions 130 with stages 56 camera / 28 starts / 26 successes, and that window's success latency n=88, median 671 ms / p95 5,843 ms, exactly as reported on 2026-11-14. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 8 00:00 PST → Nov 15 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-08 → 2026-11-14 PT
Primary definition: 110 sessions → 52 camera opens → 28 optimize starts → 26 successes.
Conversions: sessions→camera 47.3% (52/110), camera→optimize-start 53.8% (28/52), start→success n/a (26 successes vs 28 starts — independent stage counts, not a same-session chain; starts by version = v1.6 25 sessions / 94 events, v1.7 1 session / 1 event, NULL 2 sessions / 3 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 22 sessions / 75 events.
Daily distinct sessions (PT): Nov 8: 38, 9: 18, 10: 20, 11: 11, 12: 7, 13: 9, 14: 7.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=93 latency-bearing events (of 96 success events), median 680 ms, p95 9,515 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 26 sessions (96 events)
- paywall_view: 20 sessions (28 events) — success→paywall 76.9%
- trial_start: 0 sessions (0 events) in this trailing window — the two Nov 7 PT yearly/stripe/web trial sessions already reported 2026-11-08 fall outside this window (Nov 8–14); no new trial sessions since. One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 8 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 5.0% (1/20). Not exception (b) (1 < 5). All-time ProTune purchase_success = 12 events / 9 sessions; all-time trial_start = 5 events / 2 sessions (unchanged since the 2026-11-08 run).
Supporting (distinct sessions / events): paywall_trigger 19 / 28, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 16 / 22, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-15 (through ~17:22 PST)
10 sessions → 7 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 70.0% (7/10, partial day, small n). Revenue today: paywall_view 3 sessions, paywall_trigger 3, paywall_plan_select 0, purchase_start 0, paywall_dismiss 3, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 13 events.

### Verdict
Silent run. sessions→camera 47.3% vs last reported 61.6% (Nov 1–7) is −14.3pp — under the 20pp threshold; vs the operational baseline 40.1% it is +7.2pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (53.8%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (28 vs 26), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +2.1pp vs baseline, +0.7pp vs last reported — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.

## Weekly run 2026-11-16 — window 2026-11-09 → 2026-11-15 PT (trailing 7 complete days)

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 8–14 PT distinct sessions 110 with stages 52 camera / 28 starts / 26 successes, and that window's success latency n=93, median 680 ms / p95 9,515 ms, exactly as reported on 2026-11-15. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 9 00:00 PST → Nov 16 00:00 PST), with DST-aware PT dates for daily grouping.

### Primary funnel
86 sessions → 51 camera opens → 29 optimize starts → 28 successes.
Conversions: sessions→camera 59.3% (51/86), camera→optimize-start 56.9% (29/51), start→success n/a (28 successes vs 29 starts — independent stage counts, not a same-session chain; starts by version = v1.6 27 sessions / 91 events, v1.7 1 session / 1 event, NULL 1 session / 2 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 24 sessions / 76 events.
Daily distinct sessions (PT): Nov 9: 18, 10: 20, 11: 11, 12: 7, 13: 9, 14: 7, 15: 14.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=91 latency-bearing events (of 93 success events), median 576 ms, p95 9,515 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 28 sessions (93 events)
- paywall_view: 21 sessions (31 events) — success→paywall 75.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 4.8% (1/21) vs revenue baseline 2.9% (2/69), +1.9pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (the Nov 15 purchase is new since the 2026-11-15 run's all-time count of 12/9).
Supporting (distinct sessions / events): paywall_trigger 21 / 32, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 18 / 27, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-16 (through ~09:22 PST)
4 sessions → 3 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 75.0% (3/4, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_dismiss 1, paywall_plan_select 0, purchase_start 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 4 events.

### Verdict
Silent run. sessions→camera 59.3% vs last reported 61.6% (Nov 1–7) is −2.3pp — under the 20pp threshold; vs the operational baseline 40.1% it is +19.2pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (56.9%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (29 vs 28), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +1.9pp vs baseline, essentially flat vs the prior week's 5.0% — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-16

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 8–14 PT distinct sessions 110 with stages 52 camera / 28 starts / 26 successes, and that window's success latency n=93, median 680 ms / p95 9,515 ms, exactly as reported on 2026-11-15; the trailing window below also matches this morning's weekly run 2026-11-16 figures exactly. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 9 00:00 PST → Nov 16 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-09 → 2026-11-15 PT
Primary definition: 86 sessions → 51 camera opens → 29 optimize starts → 28 successes.
Conversions: sessions→camera 59.3% (51/86), camera→optimize-start 56.9% (29/51), start→success n/a (28 successes vs 29 starts — independent stage counts, not a same-session chain; starts by version = v1.6 27 sessions / 91 events, v1.7 1 session / 1 event, NULL 1 session / 2 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 24 sessions / 76 events.
Daily distinct sessions (PT): Nov 9: 18, 10: 20, 11: 11, 12: 7, 13: 9, 14: 7, 15: 14.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=91 latency-bearing events (of 93 success events), median 576 ms, p95 9,515 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 28 sessions (93 events)
- paywall_view: 21 sessions (31 events) — success→paywall 75.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 4.8% (1/21) vs revenue baseline 2.9% (2/69), +1.9pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (unchanged since this morning's weekly run).
Supporting (distinct sessions / events): paywall_trigger 21 / 32, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 18 / 27, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-16 (through ~17:22 PST)
10 sessions → 6 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 60.0% (6/10, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 4 events.

### Verdict
Silent run. sessions→camera 59.3% vs last reported 61.6% (Nov 1–7) is −2.3pp — under the 20pp threshold; vs the operational baseline 40.1% it is +19.2pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (56.9%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (29 vs 28), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +1.9pp vs baseline, essentially flat vs the prior week's 5.0% — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-17

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 9–15 PT distinct sessions 86 with stages 51 camera / 29 starts / 28 successes, and that window's success latency n=91, median 576 ms / p95 9,515 ms, exactly as reported on 2026-11-16. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 10 00:00 PST → Nov 17 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-10 → 2026-11-16 PT
Primary definition: 79 sessions → 44 camera opens → 23 optimize starts → 22 successes.
Conversions: sessions→camera 55.7% (44/79), camera→optimize-start 52.3% (23/44), start→success n/a (22 successes vs 23 starts — independent stage counts, not a same-session chain; starts by version = v1.6 22 sessions / 65 events, v1.7 1 session / 1 event; starts and successes are now near parity). ao_tap: 19 sessions / 53 events.
Daily distinct sessions (PT): Nov 10: 20, 11: 11, 12: 7, 13: 9, 14: 7, 15: 14, 16: 11.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=65 latency-bearing events (of 65 success events), median 576 ms, p95 19,851 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 22 sessions (65 events)
- paywall_view: 17 sessions (25 events) — success→paywall 77.3%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 5.9% (1/17) vs revenue baseline 2.9% (2/69), +3.0pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (unchanged since the 2026-11-16 run).
Supporting (distinct sessions / events): paywall_trigger 17 / 26, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 14 / 21, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-17 (through ~17:23 PST)
5 sessions → 3 camera opens → 1 optimize start → 0 successes. Conversions: sessions→camera 60.0% (3/5, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions.

### Verdict
Silent run. sessions→camera 55.7% vs last reported 61.6% (Nov 1–7) is −5.9pp — under the 20pp threshold; vs the operational baseline 40.1% it is +15.6pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (52.3%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (23 vs 22), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.0pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-18

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 10–16 PT distinct sessions 79 with stages 44 camera / 23 starts / 22 successes, and that window's success latency n=65, median 576 ms / p95 19,851 ms, exactly as reported on 2026-11-17. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 11 00:00 PST → Nov 18 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-11 → 2026-11-17 PT
Primary definition: 66 sessions → 40 camera opens → 21 optimize starts → 19 successes.
Conversions: sessions→camera 60.6% (40/66), camera→optimize-start 52.5% (21/40), start→success n/a (19 successes vs 21 starts — independent stage counts, not a same-session chain; starts by version = v1.6 19 sessions / 52 events, v1.7 1 session / 1 event, NULL 1 session / 1 event; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 17 sessions / 46 events.
Daily distinct sessions (PT): Nov 11: 11, 12: 7, 13: 9, 14: 7, 15: 14, 16: 11, 17: 7.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=52 latency-bearing events (of 52 success events), median 592 ms, p95 20,964 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 19 sessions (52 events)
- paywall_view: 15 sessions (22 events) — success→paywall 78.9%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 6.7% (1/15) vs revenue baseline 2.9% (2/69), +3.8pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (unchanged since the 2026-11-16 run).
Supporting (distinct sessions / events): paywall_trigger 15 / 23, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 12 / 18, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-18 (through ~17:22 PST)
5 sessions → 3 camera opens → 1 optimize start → 0 successes. Conversions: sessions→camera 60.0% (3/5, partial day, small n). Revenue today: no paywall or revenue events so far (paywall_view 0, trial_start 0, purchase_success 0). ao_tap 0 sessions.

### Verdict
Silent run. sessions→camera 60.6% vs last reported 61.6% (Nov 1–7) is −1.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +20.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (52.5%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (21 vs 19), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.8pp vs baseline, +2.4pp vs last reported — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-19

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 11–17 PT distinct sessions 66 with stages 40 camera / 21 starts / 19 successes, and that window's success latency n=52, median 592 ms / p95 20,964 ms, exactly as reported on 2026-11-18. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 12 00:00 PST → Nov 19 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-12 → 2026-11-18 PT
Primary definition: 63 sessions → 43 camera opens → 21 optimize starts → 19 successes.
Conversions: sessions→camera 68.3% (43/63), camera→optimize-start 48.8% (21/43), start→success n/a (19 successes vs 21 starts — independent stage counts, not a same-session chain; starts by version = v1.6 19 sessions / 52 events, v1.7 1 session / 1 event, NULL 1 session / 1 event; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 17 sessions / 44 events.
Daily distinct sessions (PT): Nov 12: 7, 13: 9, 14: 7, 15: 14, 16: 11, 17: 7, 18: 8.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=52 latency-bearing events (of 52 success events), median 592 ms, p95 20,964 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 19 sessions (52 events)
- paywall_view: 14 sessions (21 events) — success→paywall 73.7%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 7.1% (1/14) vs revenue baseline 2.9% (2/69), +4.2pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (unchanged since the 2026-11-16 run).
Supporting (distinct sessions / events): paywall_trigger 14 / 22, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 12 / 18, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-19 (through ~17:22 PST)
9 sessions → 8 camera opens → 7 optimize starts → 7 successes. Conversions: sessions→camera 88.9% (8/9, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_plan_select 0, purchase_start 0, paywall_dismiss 2, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 5 sessions / 12 events.

### Verdict
Silent run. sessions→camera 68.3% vs last reported 61.6% (Nov 1–7) is +6.7pp — under the 20pp threshold; vs the operational baseline 40.1% it is +28.2pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (48.8%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (21 vs 19), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +4.2pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-20

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 12–18 PT distinct sessions 63 with stages 43 camera / 21 starts / 19 successes, and that window's success latency n=52, median 592 ms / p95 20,964 ms, exactly as reported on 2026-11-19. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 13 00:00 PST → Nov 20 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-13 → 2026-11-19 PT
Primary definition: 67 sessions → 50 camera opens → 28 optimize starts → 26 successes.
Conversions: sessions→camera 74.6% (50/67), camera→optimize-start 56.0% (28/50), start→success n/a (26 successes vs 28 starts — independent stage counts, not a same-session chain; starts by version = v1.6 25 sessions / 64 events, v1.7 1 session / 1 event, NULL 2 sessions / 2 events; older versions still emit success without start, but the under-count has essentially closed — starts and successes are now near parity). ao_tap: 22 sessions / 55 events.
Daily distinct sessions (PT): Nov 13: 9, 14: 7, 15: 14, 16: 11, 17: 7, 18: 8, 19: 11.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=64 latency-bearing events (of 65 success events), median 575.5 ms, p95 19,851 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 26 sessions (65 events)
- paywall_view: 17 sessions (25 events) — success→paywall 65.4%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 5.9% (1/17) vs revenue baseline 2.9% (2/69), +3.0pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (unchanged since the 2026-11-16 run).
Supporting (distinct sessions / events): paywall_trigger 17 / 26, paywall_plan_select 2 / 4, purchase_start 2 / 4, checkout_redirect 0 / 0, paywall_dismiss 15 / 22, purchase_restore 0 / 0, purchase_cancelled 1 / 3, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-20 (through ~17:22 PST)
11 sessions → 6 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 54.5% (6/11, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 2 events.

### Verdict
Silent run. sessions→camera 74.6% vs last reported 61.6% (Nov 1–7) is +13.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +34.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (56.0%) reflects the known, already-reported instrumentation break and its continuing v1.6 recovery — starts and successes are now near parity (28 vs 26), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.0pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-21

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 13–19 PT distinct sessions 67 with stages 50 camera / 28 starts / 26 successes, and that window's success latency n=64, median 575.5 ms / p95 19,851 ms, exactly as reported on 2026-11-20. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 14 00:00 PST → Nov 21 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-14 → 2026-11-20 PT
Primary definition: 70 sessions → 49 camera opens → 26 optimize starts → 24 successes.
Conversions: sessions→camera 70.0% (49/70), camera→optimize-start 53.1% (26/49), start→success n/a (24 successes vs 26 starts — independent stage counts, not a same-session chain; starts by version = v1.6 21 sessions / 55 events, v1.7 1 session / 1 event, v1.8 2 sessions / 3 events, NULL 2 sessions / 2 events; starts and successes are now near parity). ao_tap: 22 sessions / 53 events.
Daily distinct sessions (PT): Nov 14: 7, 15: 14, 16: 11, 17: 7, 18: 8, 19: 11, 20: 12.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=57 latency-bearing events (of 58 success events), median 567 ms, p95 9,039 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 24 sessions (58 events)
- paywall_view: 14 sessions (24 events) — success→paywall 58.3%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 7.1% (1/14) vs revenue baseline 2.9% (2/69), +4.2pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 13 events / 10 sessions (unchanged since the 2026-11-16 run).
Supporting (distinct sessions / events): paywall_trigger 14 / 25, paywall_plan_select 2 / 10, purchase_start 2 / 10, checkout_redirect 0 / 0, paywall_dismiss 12 / 21, purchase_restore 1 / 1, purchase_cancelled 1 / 9, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-21 (through ~17:22 PST)
4 sessions → 3 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 75.0% (3/4, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 70.0% vs last reported 61.6% (Nov 1–7) is +8.4pp — under the 20pp threshold; vs the operational baseline 40.1% it is +29.9pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (53.1%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now near parity (26 vs 24), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +4.2pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-22

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 14–20 PT distinct sessions 70 with stages 49 camera / 26 starts / 24 successes, and that window's success latency n=57, median 567 ms / p95 9,039 ms, exactly as reported on 2026-11-21. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 15 00:00 PST → Nov 22 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-15 → 2026-11-21 PT
Primary definition: 68 sessions → 47 camera opens → 24 optimize starts → 22 successes.
Conversions: sessions→camera 69.1% (47/68), camera→optimize-start 51.1% (24/47), start→success n/a (22 successes vs 24 starts — independent stage counts, not a same-session chain; starts by version = v1.6 19 sessions / 45 events, v1.7 1 session / 1 event, v1.8 2 sessions / 3 events, NULL 2 sessions / 2 events; starts and successes are now near parity). ao_tap: 20 sessions / 42 events.
Daily distinct sessions (PT): Nov 15: 14, 16: 11, 17: 7, 18: 8, 19: 11, 20: 12, 21: 5.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=47 latency-bearing events (of 48 success events), median 549 ms, p95 7,952 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 22 sessions (48 events)
- paywall_view: 12 sessions (21 events) — success→paywall 54.5%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 15 PT monthly/storekit v1.6 iOS) — paywall_view→purchase_success 8.3% (1/12) vs revenue baseline 2.9% (2/69), +5.4pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions (the 11th session is today's Nov 22 purchase, outside this window — see below).
Supporting (distinct sessions / events): paywall_trigger 12 / 22, paywall_plan_select 2 / 10, purchase_start 2 / 10, checkout_redirect 0 / 0, paywall_dismiss 10 / 19, purchase_restore 1 / 1, purchase_cancelled 1 / 9, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-22 (through ~17:22 PST)
19 sessions → 17 camera opens → 8 optimize starts → 8 successes. Conversions: sessions→camera 89.5% (17/19, partial day, small n). Revenue today: paywall_view 9 sessions, paywall_trigger 9, paywall_plan_select 1, purchase_start 1, paywall_dismiss 8, checkout_redirect 0, trial_start 0, purchase_success 1 (monthly/storekit, v1.8, iOS). ao_tap 5 sessions / 16 events.

### Verdict
Silent run. sessions→camera 69.1% vs last reported 61.6% (Nov 1–7) is +7.5pp — under the 20pp threshold; vs the operational baseline 40.1% it is +29.0pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (51.1%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now near parity (24 vs 22), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +5.4pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Weekly run 2026-11-23 — window 2026-11-16 → 2026-11-22 PT (trailing 7 complete days)

Method: all counts filtered app='photo-recipes' (SELECT only, SSH wrapper route). Validation: this run's queries reproduced the prior window exactly — Nov 15–21 PT distinct sessions 68 with stages 47 camera / 24 starts / 22 successes, success latency n=47, median 549 ms / p95 7,952 ms, daily sessions and all revenue/supporting counts exactly as reported on 2026-11-22. Window boundaries used true PT midnights (Nov 16 00:00 PST → Nov 23 00:00 PST).

### Primary funnel
79 sessions → 57 camera opens → 28 optimize starts → 26 successes.
Conversions: sessions→camera 72.2% (57/79), camera→optimize-start 49.1% (28/57), start→success n/a (26 successes vs 28 starts — independent stage counts, not a same-session chain; starts by version = v1.6 13 sessions / 26 events, v1.8 12 sessions / 36 events, v1.7 1 session / 1 event, NULL 2 sessions / 2 events; starts and successes are now near parity, and v1.8 — live since 2026-11-21 — now emits starts). ao_tap: 21 sessions / 48 events.
Daily distinct sessions (PT): Nov 16: 11, 17: 7, 18: 8, 19: 11, 20: 12, 21: 5, 22: 25.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=61 latency-bearing events (of 62 success events), median 701 ms, p95 9,667 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 26 sessions (62 events)
- paywall_view: 17 sessions (25 events) — success→paywall 65.4%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS — the purchase noted as "today" in the 2026-11-22 run, now inside the trailing window) — paywall_view→purchase_success 5.9% (1/17) vs revenue baseline 2.9% (2/69), +3.0pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 17 / 26, paywall_plan_select 2 / 10, purchase_start 2 / 10, checkout_redirect 0 / 0, paywall_dismiss 15 / 22, purchase_restore 1 / 1, purchase_cancelled 1 / 9, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-23 (through ~09:22 PST)
5 sessions → 3 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 60.0% (3/5, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_dismiss 1, paywall_plan_select 0, purchase_start 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 3 events.

### Verdict
Silent run. sessions→camera 72.2% vs last reported 61.6% (Nov 1–7) is +10.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +32.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (49.1%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now near parity (28 vs 26), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.0pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-23

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 15–21 PT distinct sessions 68 with stages 47 camera / 24 starts / 22 successes, and that window's success latency n=47, median 549 ms / p95 7,952 ms, exactly as reported on 2026-11-22. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 16 00:00 PST → Nov 23 00:00 PST), with DST-aware PT dates for daily grouping. The trailing window below also matches this morning's weekly run 2026-11-23 figures exactly.

### Trailing 7 complete days — window 2026-11-16 → 2026-11-22 PT
Primary definition: 79 sessions → 57 camera opens → 28 optimize starts → 26 successes.
Conversions: sessions→camera 72.2% (57/79), camera→optimize-start 49.1% (28/57), start→success n/a (26 successes vs 28 starts — independent stage counts, not a same-session chain; starts by version = v1.6 13 sessions / 26 events, v1.8 12 sessions / 36 events, v1.7 1 session / 1 event, NULL 2 sessions / 2 events; starts and successes are now near parity, and v1.8 — live since 2026-11-21 — now emits starts). ao_tap: 21 sessions / 48 events.
Daily distinct sessions (PT): Nov 16: 11, 17: 7, 18: 8, 19: 11, 20: 12, 21: 5, 22: 25.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=61 latency-bearing events (of 62 success events), median 701 ms, p95 9,667 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 26 sessions (62 events)
- paywall_view: 17 sessions (25 events) — success→paywall 65.4%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 5.9% (1/17) vs revenue baseline 2.9% (2/69), +3.0pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 17 / 26, paywall_plan_select 2 / 10, purchase_start 2 / 10, checkout_redirect 0 / 0, paywall_dismiss 15 / 22, purchase_restore 1 / 1, purchase_cancelled 1 / 9, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-23 (through ~17:22 PST)
11 sessions → 7 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 63.6% (7/11, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 3 events.

### Verdict
Silent run. sessions→camera 72.2% vs last reported 61.6% (Nov 1–7) is +10.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +32.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (49.1%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now near parity (28 vs 26), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.0pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-24

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 16–22 PT distinct sessions 79 with stages 57 camera / 28 starts / 26 successes, and that window's success latency n=61, median 701 ms / p95 9,667 ms, exactly as reported on 2026-11-23. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 17 00:00 PST → Nov 24 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-17 → 2026-11-23 PT
Primary definition: 80 sessions → 59 camera opens → 27 optimize starts → 25 successes.
Conversions: sessions→camera 73.8% (59/80), camera→optimize-start 45.8% (27/59), start→success n/a (25 successes vs 27 starts — independent stage counts, not a same-session chain; starts by version = v1.6 11 sessions / 22 events, v1.8 13 sessions / 37 events, v1.7 1 session / 1 event, NULL 2 sessions / 2 events; starts and successes are now near parity). ao_tap: 20 sessions / 47 events.
Daily distinct sessions (PT): Nov 17: 7, 18: 8, 19: 11, 20: 12, 21: 5, 22: 25, 23: 12.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=58 latency-bearing events (of 59 success events), median 597.5 ms, p95 13,131 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 25 sessions (59 events)
- paywall_view: 17 sessions (25 events) — success→paywall 68.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 5.9% (1/17) vs revenue baseline 2.9% (2/69), +3.0pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 17 / 26, paywall_plan_select 2 / 10, purchase_start 2 / 10, checkout_redirect 0 / 0, paywall_dismiss 15 / 22, purchase_restore 1 / 1, purchase_cancelled 1 / 9, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-24 (through ~17:22 PST)
8 sessions → 7 camera opens → 3 optimize starts → 3 successes. Conversions: sessions→camera 87.5% (7/8, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_plan_select 1, purchase_start 1, paywall_dismiss 2, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 9 events.

### Verdict
Silent run. sessions→camera 73.8% vs last reported 61.6% (Nov 1–7) is +12.2pp — under the 20pp threshold; vs the operational baseline 40.1% it is +33.7pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (45.8%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now near parity (27 vs 25), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.0pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-25

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 17–23 PT distinct sessions 80 with stages 59 camera / 27 starts / 25 successes, and that window's success latency n=58, median 597.5 ms / p95 13,131 ms, exactly as reported on 2026-11-24. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 18 00:00 PST → Nov 25 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-18 → 2026-11-24 PT
Primary definition: 85 sessions → 66 camera opens → 28 optimize starts → 27 successes.
Conversions: sessions→camera 77.6% (66/85), camera→optimize-start 42.4% (28/66), start→success n/a (27 successes vs 28 starts — independent stage counts, not a same-session chain; starts by version = v1.6 11 sessions / 20 events, v1.8 15 sessions / 44 events, v1.7 1 session / 1 event, NULL 1 session / 1 event; starts and successes are now near parity). ao_tap: 22 sessions / 54 events.
Daily distinct sessions (PT): Nov 18: 8, 19: 11, 20: 12, 21: 5, 22: 25, 23: 12, 24: 12.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=63 latency-bearing events (of 64 success events), median 708 ms, p95 9,667 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 27 sessions (64 events)
- paywall_view: 20 sessions (28 events) — success→paywall 74.1%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 5.0% (1/20) vs revenue baseline 2.9% (2/69), +2.1pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 20 / 29, paywall_plan_select 3 / 11, purchase_start 3 / 11, checkout_redirect 0 / 0, paywall_dismiss 18 / 25, purchase_restore 1 / 1, purchase_cancelled 2 / 10, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-25 (through ~17:22 PST)
5 sessions → 3 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 60.0% (3/5, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 2 events.

### Verdict
Silent run. sessions→camera 77.6% vs last reported 61.6% (Nov 1–7) is +16.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +37.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.4%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now near parity (28 vs 27), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +2.1pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-26

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 18–24 PT distinct sessions 85 with stages 66 camera / 28 starts / 27 successes, and that window's success latency n=63, median 708 ms / p95 9,667 ms, exactly as reported on 2026-11-25. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 19 00:00 PST → Nov 26 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-19 → 2026-11-25 PT
Primary definition: 82 sessions → 63 camera opens → 27 optimize starts → 27 successes.
Conversions: sessions→camera 76.8% (63/82), camera→optimize-start 42.9% (27/63), start→success n/a (27 successes vs 27 starts — independent stage counts, not a same-session chain; starts by version = v1.6 9 sessions / 16 events, v1.8 16 sessions / 46 events, v1.7 1 session / 1 event, NULL 1 session / 1 event; starts and successes are now at parity). ao_tap: 22 sessions / 55 events.
Daily distinct sessions (PT): Nov 19: 11, 20: 12, 21: 5, 22: 25, 23: 12, 24: 12, 25: 5.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=62 latency-bearing events (of 63 success events), median 614.5 ms, p95 9,667 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 27 sessions (63 events)
- paywall_view: 20 sessions (28 events) — success→paywall 74.1%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 5.0% (1/20) vs revenue baseline 2.9% (2/69), +2.1pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 20 / 29, paywall_plan_select 3 / 11, purchase_start 3 / 11, checkout_redirect 0 / 0, paywall_dismiss 18 / 25, purchase_restore 1 / 1, purchase_cancelled 2 / 10, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-26 (through ~17:22 PST)
5 sessions → 5 camera opens → 3 optimize starts → 3 successes. Conversions: sessions→camera 100.0% (5/5, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 9 events.

### Verdict
Silent run. sessions→camera 76.8% vs last reported 61.6% (Nov 1–7) is +15.2pp — under the 20pp threshold; vs the operational baseline 40.1% it is +36.7pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.9%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (27 vs 27), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +2.1pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-27

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 19–25 PT distinct sessions 82 with stages 63 camera / 27 starts / 27 successes, and that window's success latency n=62, median 614.5 ms / p95 9,667 ms, exactly as reported on 2026-11-26. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 20 00:00 PST → Nov 27 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-20 → 2026-11-26 PT
Primary definition: 78 sessions → 61 camera opens → 24 optimize starts → 24 successes.
Conversions: sessions→camera 78.2% (61/78), camera→optimize-start 39.3% (24/61), start→success n/a (24 successes vs 24 starts — independent stage counts, not a same-session chain; starts by version = v1.8 21 sessions / 67 events, v1.6 2 sessions / 2 events, v1.7 1 session / 1 event; starts and successes are now at parity). ao_tap: 21 sessions / 54 events.
Daily distinct sessions (PT): Nov 20: 12, 21: 5, 22: 25, 23: 12, 24: 12, 25: 5, 26: 7.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=69 latency-bearing events (of 69 success events), median 622 ms, p95 11,173 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 24 sessions (69 events)
- paywall_view: 18 sessions (25 events) — success→paywall 75.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 5.6% (1/18) vs revenue baseline 2.9% (2/69), +2.7pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 18 / 26, paywall_plan_select 3 / 11, purchase_start 3 / 11, checkout_redirect 0 / 0, paywall_dismiss 16 / 22, purchase_restore 1 / 1, purchase_cancelled 2 / 10, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-27 (through ~17:22 PST)
3 sessions → 3 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 100.0% (3/3, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 2 events.

### Verdict
Silent run. sessions→camera 78.2% vs last reported 61.6% (Nov 1–7) is +16.6pp — under the 20pp threshold; vs the operational baseline 40.1% it is +38.1pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (39.3%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (24 vs 24), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +2.7pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-28

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 20–26 PT distinct sessions 78 with stages 61 camera / 24 starts / 24 successes, and that window's success latency n=69, median 622 ms / p95 11,173 ms, exactly as reported on 2026-11-27. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 21 00:00 PST → Nov 28 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-21 → 2026-11-27 PT
Primary definition: 71 sessions → 57 camera opens → 23 optimize starts → 23 successes.
Conversions: sessions→camera 80.3% (57/71), camera→optimize-start 40.4% (23/57), start→success n/a (23 successes vs 23 starts — independent stage counts, not a same-session chain; starts by version = v1.8 20 sessions / 65 events, v1.6 3 sessions / 3 events; starts and successes are now at parity). ao_tap: 20 sessions / 53 events.
Daily distinct sessions (PT): Nov 21: 5, 22: 25, 23: 12, 24: 12, 25: 5, 26: 7, 27: 5.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=68 latency-bearing events (of 68 success events), median 619.5 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 23 sessions (68 events)
- paywall_view: 17 sessions (20 events) — success→paywall 73.9%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 5.9% (1/17) vs revenue baseline 2.9% (2/69), +3.0pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 17 / 20, paywall_plan_select 2 / 2, purchase_start 2 / 2, checkout_redirect 0 / 0, paywall_dismiss 15 / 17, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-28 (through ~17:22 PST)
4 sessions → 3 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 75.0% (3/4, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 80.3% vs last reported 61.6% (Nov 1–7) is +18.7pp — under the 20pp threshold; vs the operational baseline 40.1% it is +40.2pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (40.4%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (23 vs 23), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.0pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-29

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 21–27 PT distinct sessions 71 with stages 57 camera / 23 starts / 23 successes, and that window's success latency n=68, median 619.5 ms / p95 12,091 ms, exactly as reported on 2026-11-28. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 22 00:00 PST → Nov 29 00:00 PST), with DST-aware PT dates for daily grouping. Per-day check: Nov 21 and Nov 28 each contributed 5 sessions / 4 camera / 1 start / 1 success session (1 success event each), so the trailing totals matching the prior window exactly is a verified coincidence, not a window error.

### Trailing 7 complete days — window 2026-11-22 → 2026-11-28 PT
Primary definition: 71 sessions → 57 camera opens → 23 optimize starts → 23 successes.
Conversions: sessions→camera 80.3% (57/71), camera→optimize-start 40.4% (23/57), start→success n/a (23 successes vs 23 starts — independent stage counts, not a same-session chain; starts by version = v1.8 21 sessions / 66 events, v1.6 2 sessions / 2 events; starts and successes are now at parity). ao_tap: 20 sessions / 53 events.
Daily distinct sessions (PT): Nov 22: 25, 23: 12, 24: 12, 25: 5, 26: 7, 27: 5, 28: 5.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=68 latency-bearing events (of 68 success events), median 619.5 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 23 sessions (68 events)
- paywall_view: 16 sessions (19 events) — success→paywall 69.6%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Nov 22 PT monthly/storekit v1.8 iOS) — paywall_view→purchase_success 6.3% (1/16) vs revenue baseline 2.9% (2/69), +3.4pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 16 / 19, paywall_plan_select 2 / 2, purchase_start 2 / 2, checkout_redirect 0 / 0, paywall_dismiss 14 / 16, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-29 (through ~17:22 PST)
2 sessions → 1 camera open → 1 optimize start → 1 success. Conversions: sessions→camera 50.0% (1/2, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 80.3% vs last reported 61.6% (Nov 1–7) is +18.7pp — under the 20pp threshold; vs the operational baseline 40.1% it is +40.2pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (40.4%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (23 vs 23), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success +3.4pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Weekly run 2026-11-30 — window 2026-11-23 → 2026-11-29 PT (trailing 7 complete days)

Method: all counts filtered app='photo-recipes' (SELECT only, SSH wrapper route). Validation: this run's queries reproduced the prior window exactly — Nov 22–28 PT distinct sessions 71 with stages 57 camera / 23 starts / 23 successes, and that window's success latency n=68, median 619.5 ms / p95 12,091 ms, exactly as reported on 2026-11-29. Window boundaries used true PT midnights (Nov 23 00:00 PST → Nov 30 00:00 PST).

### Primary funnel
49 sessions → 38 camera opens → 15 optimize starts → 15 successes.
Conversions: sessions→camera 77.6% (38/49), camera→optimize-start 39.5% (15/38), start→success n/a (15 successes vs 15 starts — independent stage counts, not a same-session chain; starts by version = v1.8 13 sessions / 35 events, v1.6 2 sessions / 2 events; starts and successes are now at parity). ao_tap: 15 sessions / 31 events.
Daily distinct sessions (PT): Nov 23: 12, 24: 12, 25: 5, 26: 7, 27: 5, 28: 5, 29: 3.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=37 latency-bearing events (of 37 success events), median 630 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 15 sessions (37 events)
- paywall_view: 5 sessions (6 events) — success→paywall 33.3%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/5) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 5 / 6, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 5 / 6, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-30 (through ~09:22 PST)
3 sessions → 2 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera 66.7% (2/3, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 1, purchase_start 1, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions.

### Verdict
Silent run. sessions→camera 77.6% vs last reported 61.6% (Nov 1–7) is +16.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +37.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (39.5%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (15 vs 15), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-11-30

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 22–28 PT distinct sessions 71 with stages 57 camera / 23 starts / 23 successes, and that window's success latency n=68, median 619.5 ms / p95 12,091 ms, exactly as reported on 2026-11-29; the trailing window below also matches this morning's weekly run 2026-11-30 figures exactly. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 23 00:00 PST → Nov 30 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-23 → 2026-11-29 PT
Primary definition: 49 sessions → 38 camera opens → 15 optimize starts → 15 successes.
Conversions: sessions→camera 77.6% (38/49), camera→optimize-start 39.5% (15/38), start→success n/a (15 successes vs 15 starts — independent stage counts, not a same-session chain; starts by version = v1.8 13 sessions / 35 events, v1.6 2 sessions / 2 events; starts and successes are now at parity). ao_tap: 15 sessions / 31 events.
Daily distinct sessions (PT): Nov 23: 12, 24: 12, 25: 5, 26: 7, 27: 5, 28: 5, 29: 3.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=37 latency-bearing events (of 37 success events), median 630 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 15 sessions (37 events)
- paywall_view: 5 sessions (6 events) — success→paywall 33.3%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/5) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 5 / 6, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 5 / 6, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-11-30 (through ~17:22 PST)
5 sessions → 3 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 60.0% (3/5, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_plan_select 1, purchase_start 1, paywall_dismiss 2, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 4 events.

### Verdict
Silent run. sessions→camera 77.6% vs last reported 61.6% (Nov 1–7) is +16.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +37.5pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (39.5%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (15 vs 15), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-01

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 23–29 PT distinct sessions 49 with stages 38 camera / 15 starts / 15 successes, and that window's success latency n=37, median 630 ms / p95 12,091 ms, exactly as reported on 2026-11-30. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 24 00:00 PST → Dec 1 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-24 → 2026-11-30 PT
Primary definition: 44 sessions → 33 camera opens → 15 optimize starts → 15 successes.
Conversions: sessions→camera 75.0% (33/44), camera→optimize-start 45.5% (15/33), start→success n/a (15 successes vs 15 starts — independent stage counts, not a same-session chain; starts by version = v1.8 13 sessions / 39 events, v1.6 2 sessions / 2 events; starts and successes are now at parity). ao_tap: 15 sessions / 32 events.
Daily distinct sessions (PT): Nov 24: 12, 25: 5, 26: 7, 27: 5, 28: 5, 29: 3, 30: 7.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=41 latency-bearing events (of 41 success events), median 630 ms, p95 11,173 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 15 sessions (41 events)
- paywall_view: 6 sessions (7 events) — success→paywall 40.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/6) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 6 / 7, paywall_plan_select 2 / 2, purchase_start 2 / 2, checkout_redirect 0 / 0, paywall_dismiss 6 / 6, purchase_restore 0 / 0, purchase_cancelled 2 / 2, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-01 (through ~17:22 PST)
6 sessions → 6 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 100.0% (6/6, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 2 events.

### Verdict
Silent run. sessions→camera 75.0% vs last reported 61.6% (Nov 1–7) is +13.4pp — under the 20pp threshold; vs the operational baseline 40.1% it is +34.9pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (45.5%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (15 vs 15), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-02

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 24–30 PT distinct sessions 44 with stages 33 camera / 15 starts / 15 successes, and that window's success latency n=41, median 630 ms / p95 11,173 ms, exactly as reported on 2026-12-01. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 25 00:00 PST → Dec 2 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-25 → 2026-12-01 PT
Primary definition: 38 sessions → 28 camera opens → 14 optimize starts → 14 successes.
Conversions: sessions→camera 73.7% (28/38), camera→optimize-start 50.0% (14/28), start→success n/a (14 successes vs 14 starts — independent stage counts, not a same-session chain; starts by version = v1.8 13 sessions / 35 events, v1.6 1 session / 1 event; starts and successes are now at parity). ao_tap: 14 sessions / 25 events.
Daily distinct sessions (PT): Nov 25: 5, 26: 7, 27: 5, 28: 5, 29: 3, 30: 7, Dec 1: 6.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=36 latency-bearing events (of 36 success events), median 623.5 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 14 sessions (36 events)
- paywall_view: 4 sessions (5 events) — success→paywall 28.6%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/4) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 4 / 5, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 4 / 4, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-02 (through ~17:22 PST)
4 sessions → 0 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera 0.0% (0/4, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions / 0 events.

### Verdict
Silent run. sessions→camera 73.7% vs last reported 61.6% (Nov 1–7) is +12.1pp — under the 20pp threshold; vs the operational baseline 40.1% it is +33.6pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (50.0%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (14 vs 14), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-03

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 25–Dec 1 PT distinct sessions 38 with stages 28 camera / 14 starts / 14 successes, and that window's success latency n=36, median 623.5 ms / p95 12,091 ms, exactly as reported on 2026-12-02. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 26 00:00 PST → Dec 3 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-26 → 2026-12-02 PT
Primary definition: 38 sessions → 26 camera opens → 14 optimize starts → 14 successes.
Conversions: sessions→camera 68.4% (26/38), camera→optimize-start 53.8% (14/26), start→success n/a (14 successes vs 14 starts — independent stage counts, not a same-session chain; starts by version = v1.8 13 sessions / 36 events, v1.6 1 session / 1 event; starts and successes are now at parity). ao_tap: 14 sessions / 26 events.
Daily distinct sessions (PT): Nov 26: 7, 27: 5, 28: 5, 29: 3, 30: 7, Dec 1: 6, 2: 5.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=37 latency-bearing events (of 37 success events), median 660 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 14 sessions (37 events)
- paywall_view: 5 sessions (6 events) — success→paywall 35.7%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/5) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 14 events / 11 sessions.
Supporting (distinct sessions / events): paywall_trigger 5 / 6, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 5 / 5, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-03 (through ~17:22 PST)
8 sessions → 3 camera opens → 2 optimize starts → 1 success. Conversions: sessions→camera 37.5% (3/8, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 11 events.

### Verdict
Silent run. sessions→camera 68.4% vs last reported 61.6% (Nov 1–7) is +6.8pp — under the 20pp threshold; vs the operational baseline 40.1% it is +28.3pp, but that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (53.8%) reflects the known, already-reported instrumentation break and its continuing recovery — starts and successes are now at parity (14 vs 14), so the stage is effectively recovered, but it is not a new genuine stage movement and no like-for-like baseline exists for it. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-04

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 26–Dec 2 PT distinct sessions 38 with stages 26 camera / 14 starts / 14 successes, and that window's success latency n=37, median 660 ms / p95 12,091 ms, exactly as reported on 2026-12-03. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 27 00:00 PST → Dec 4 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-27 → 2026-12-03 PT
Primary definition: 40 sessions → 23 camera opens → 11 optimize starts → 10 successes.
Conversions: sessions→camera 57.5% (23/40), camera→optimize-start 47.8% (11/23), start→success n/a (10 successes vs 11 starts — independent stage counts, not a same-session chain; starts by version = v1.8 10 sessions / 26 events, v1.6 1 session / 1 event). ao_tap: 11 sessions / 25 events.
Daily distinct sessions (PT): Nov 27: 5, 28: 5, 29: 3, 30: 7, Dec 1: 6, 2: 5, 3: 9.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=26 latency-bearing events (of 26 success events), median 815 ms, p95 12,091 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 10 sessions (26 events)
- paywall_view: 5 sessions (7 events) — success→paywall 50.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/5) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 15 events / 12 sessions (the 12th session is today's Dec 4 purchase, outside this window — see below).
Supporting (distinct sessions / events): paywall_trigger 5 / 7, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 5 / 6, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-04 (through ~17:22 PST)
25 sessions → 5 camera opens → 2 optimize starts → 1 success. Conversions: sessions→camera 20.0% (5/25, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 1, purchase_start 1, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 1 (yearly/storekit, v1.8, iOS). ao_tap 2 sessions / 2 events.

### Verdict
Silent run. sessions→camera 57.5% vs last reported 61.6% (Nov 1–7) is -4.1pp — under the 20pp threshold; vs the operational baseline 40.1% it is +17.4pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (47.8%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-05

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 27–Dec 3 PT distinct sessions 40 with stages 23 camera / 11 starts / 10 successes, and that window's success latency n=26, median 815 ms / p95 12,091 ms, exactly as reported on 2026-12-04. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 28 00:00 PST → Dec 5 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-28 → 2026-12-04 PT
Primary definition: 61 sessions → 26 camera opens → 11 optimize starts → 9 successes.
Conversions: sessions→camera 42.6% (26/61), camera→optimize-start 42.3% (11/26), start→success n/a (9 successes vs 11 starts — independent stage counts, not a same-session chain; starts by version = v1.8 11 sessions / 27 events, the only version emitting starts in this window). ao_tap: 11 sessions / 25 events.
Daily distinct sessions (PT): Nov 28: 5, 29: 3, 30: 7, Dec 1: 6, 2: 5, 3: 9, 4: 26.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=25 latency-bearing events (of 25 success events), median 815 ms, p95 8,791 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 9 sessions (25 events)
- paywall_view: 6 sessions (8 events) — success→paywall 66.7%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 16.7% (1/6) vs revenue baseline 2.9% (2/69), +13.8pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 6 / 8, paywall_plan_select 2 / 2, purchase_start 2 / 2, checkout_redirect 0 / 0, paywall_dismiss 5 / 6, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-05 (through ~17:22 PST)
7 sessions → 5 camera opens → 2 optimize starts → 1 success. Conversions: sessions→camera 71.4% (5/7, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_plan_select 0, purchase_start 0, paywall_dismiss 2, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 3 sessions / 5 events.

### Verdict
Silent run. sessions→camera 42.6% vs last reported 61.6% (Nov 1–7) is -19.0pp — under the 20pp threshold; vs the operational baseline 40.1% it is +2.5pp — also under the threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.3%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +13.8pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-06

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 28–Dec 4 PT distinct sessions 61 with stages 26 camera / 11 starts / 9 successes, and that window's success latency n=25, median 815 ms / p95 8,791 ms, exactly as reported on 2026-12-05. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 29 00:00 PST → Dec 6 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-29 → 2026-12-05 PT
Primary definition: 79 sessions → 28 camera opens → 12 optimize starts → 9 successes.
Conversions: sessions→camera 35.4% (28/79), camera→optimize-start 42.9% (12/28), start→success n/a (9 successes vs 12 starts — independent stage counts, not a same-session chain; starts by version = v1.8 12 sessions / 29 events, the only version emitting starts in this window). ao_tap: 13 sessions / 29 events.
Daily distinct sessions (PT): Nov 29: 3, 30: 7, Dec 1: 6, 2: 5, 3: 9, 4: 26, 5: 23.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=26 latency-bearing events (of 26 success events), median 783 ms, p95 8,791 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 9 sessions (26 events)
- paywall_view: 8 sessions (10 events) — success→paywall 88.9%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 12.5% (1/8) vs revenue baseline 2.9% (2/69), +9.6pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 8 / 10, paywall_plan_select 2 / 2, purchase_start 2 / 2, checkout_redirect 0 / 0, paywall_dismiss 7 / 8, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-06 (through ~17:22 PST)
7 sessions → 2 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 28.6% (2/7, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 1 event.

### Verdict
Silent run. sessions→camera 35.4% vs last reported 61.6% (Nov 1–7) is -26.2pp, but vs the operational baseline 40.1% it is only -4.7pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (42.9%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +9.6pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-07

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 29–Dec 5 PT distinct sessions 79 with stages 28 camera / 12 starts / 9 successes, and that window's success latency n=26, median 783 ms / p95 8,791 ms, exactly as reported on 2026-12-06. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Nov 30 00:00 PST → Dec 7 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-11-30 → 2026-12-06 PT
Primary definition: 88 sessions → 31 camera opens → 14 optimize starts → 11 successes.
Conversions: sessions→camera 35.2% (31/88), camera→optimize-start 45.2% (14/31), start→success n/a (11 successes vs 14 starts — independent stage counts, not a same-session chain; starts by version = v1.8 14 sessions / 42 events, the only version emitting starts in this window). ao_tap: 15 sessions / 41 events.
Daily distinct sessions (PT): Nov 30: 7, Dec 1: 6, 2: 5, 3: 9, 4: 26, 5: 23, 6: 12.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=39 latency-bearing events (of 39 success events), median 578 ms, p95 16,661 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 11 sessions (39 events)
- paywall_view: 10 sessions (14 events) — success→paywall 90.9%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 10.0% (1/10) vs revenue baseline 2.9% (2/69), +7.1pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 10 / 14, paywall_plan_select 2 / 2, purchase_start 2 / 2, checkout_redirect 0 / 0, paywall_dismiss 9 / 11, purchase_restore 0 / 0, purchase_cancelled 1 / 1, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-07 (through ~17:22 PST)
5 sessions → 2 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 40.0% (2/5, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions / 0 events.

### Verdict
Silent run. sessions→camera 35.2% vs last reported 61.6% (Nov 1–7) is -26.4pp, but vs the operational baseline 40.1% it is only -4.9pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (45.2%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +7.1pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-08

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Nov 30–Dec 6 PT distinct sessions 88 with stages 31 camera / 14 starts / 11 successes, and that window's success latency n=39, median 578 ms / p95 16,661 ms, exactly as reported on 2026-12-07. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 1 00:00 PST → Dec 8 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-01 → 2026-12-07 PT
Primary definition: 86 sessions → 30 camera opens → 14 optimize starts → 11 successes.
Conversions: sessions→camera 34.9% (30/86), camera→optimize-start 46.7% (14/30), start→success n/a (11 successes vs 14 starts — independent stage counts, not a same-session chain; starts by version = v1.8 13 sessions / 37 events, NULL 1 session / 1 event). ao_tap: 14 sessions / 37 events.
Daily distinct sessions (PT): Dec 1: 6, 2: 5, 3: 9, 4: 26, 5: 23, 6: 12, 7: 5.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=34 latency-bearing events (of 35 success events), median 574.5 ms, p95 16,661 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 11 sessions (35 events)
- paywall_view: 8 sessions (11 events) — success→paywall 72.7%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 12.5% (1/8) vs revenue baseline 2.9% (2/69), +9.6pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 8 / 11, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 7 / 9, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-08 (through ~17:22 PST)
19 sessions → 4 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 21.1% (4/19, partial day, small n). Revenue today: paywall_view 2 sessions, paywall_trigger 2, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 2 sessions / 3 events.

### Verdict
Silent run. sessions→camera 34.9% vs last reported 61.6% (Nov 1–7) is -26.7pp, but vs the operational baseline 40.1% it is only -5.2pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (46.7%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +9.6pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-09

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 1–7 PT distinct sessions 86 with stages 30 camera / 14 starts / 11 successes, and that window's success latency n=34, median 574.5 ms / p95 16,661 ms, exactly as reported on 2026-12-08. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 2 00:00 PST → Dec 9 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-02 → 2026-12-08 PT
Primary definition: 101 sessions → 30 camera opens → 15 optimize starts → 12 successes.
Conversions: sessions→camera 29.7% (30/101), camera→optimize-start 50.0% (15/30), start→success n/a (12 successes vs 15 starts — independent stage counts, not a same-session chain; starts by version = v1.8 14 sessions / 38 events, NULL 1 session / 1 event). ao_tap: 15 sessions / 39 events.
Daily distinct sessions (PT): Dec 2: 5, 3: 9, 4: 26, 5: 23, 6: 12, 7: 5, 8: 21.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=35 latency-bearing events (of 36 success events), median 571 ms, p95 16,661 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 12 sessions (36 events)
- paywall_view: 10 sessions (13 events) — success→paywall 83.3%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 10.0% (1/10) vs revenue baseline 2.9% (2/69), +7.1pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 10 / 13, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 8 / 10, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-09 (through ~17:22 PST)
17 sessions → 2 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 11.8% (2/17, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 2 events.

### Verdict
Silent run. sessions→camera 29.7% vs last reported 61.6% (Nov 1–7) is -31.9pp, but vs the operational baseline 40.1% it is only -10.4pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (50.0%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +7.1pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-10

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 2–8 PT distinct sessions 101 with stages 30 camera / 15 starts / 12 successes, and that window's success latency n=35, median 571 ms / p95 16,661 ms, exactly as reported on 2026-12-09. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 3 00:00 PST → Dec 10 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-03 → 2026-12-09 PT
Primary definition: 113 sessions → 31 camera opens → 15 optimize starts → 12 successes.
Conversions: sessions→camera 27.4% (31/113), camera→optimize-start 48.4% (15/31), start→success n/a (12 successes vs 15 starts — independent stage counts, not a same-session chain; starts by version = v1.8 14 sessions / 37 events, NULL 1 session / 1 event). ao_tap: 15 sessions / 38 events.
Daily distinct sessions (PT): Dec 3: 9, 4: 26, 5: 23, 6: 12, 7: 5, 8: 21, 9: 17.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=34 latency-bearing events (of 35 success events), median 549.5 ms, p95 16,661 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 12 sessions (35 events)
- paywall_view: 9 sessions (12 events) — success→paywall 75.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 11.1% (1/9) vs revenue baseline 2.9% (2/69), +8.2pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 9 / 12, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 7 / 9, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-10 (through ~17:22 PST)
15 sessions → 1 camera open → 0 optimize starts → 0 successes. Conversions: sessions→camera 6.7% (1/15, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions / 0 events.

### Verdict
Silent run. sessions→camera 27.4% vs last reported 61.6% (Nov 1–7) is -34.2pp, but vs the operational baseline 40.1% it is only -12.7pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (48.4%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +8.2pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-11

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 3–9 PT distinct sessions 113 with stages 31 camera / 15 starts / 12 successes, and that window's success latency n=34, median 549.5 ms / p95 16,661 ms, exactly as reported on 2026-12-10. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 4 00:00 PST → Dec 11 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-04 → 2026-12-10 PT
Primary definition: 119 sessions → 28 camera opens → 13 optimize starts → 11 successes.
Conversions: sessions→camera 23.5% (28/119), camera→optimize-start 46.4% (13/28), start→success n/a (11 successes vs 13 starts — independent stage counts, not a same-session chain; starts by version = v1.8 12 sessions / 26 events, NULL 1 session / 1 event). ao_tap: 13 sessions / 27 events.
Daily distinct sessions (PT): Dec 4: 26, 5: 23, 6: 12, 7: 5, 8: 21, 9: 17, 10: 15.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=24 latency-bearing events (of 25 success events), median 574.5 ms, p95 16,661 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 11 sessions (25 events)
- paywall_view: 8 sessions (10 events) — success→paywall 72.7%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 1 session (1 event; Dec 4 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 12.5% (1/8) vs revenue baseline 2.9% (2/69), +9.6pp. Not exception (b) (1 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 8 / 10, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 6 / 7, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-11 (through ~17:22 PST)
17 sessions → 2 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera 11.8% (2/17, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions / 0 events.

### Verdict
Silent run. sessions→camera 23.5% vs last reported 61.6% (Nov 1–7) is -38.1pp, but vs the operational baseline 40.1% it is only -16.6pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (46.4%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success +9.6pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 1 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-12

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 4–10 PT distinct sessions 119 with stages 28 camera / 13 starts / 11 successes, and that window's success latency n=24, median 574.5 ms / p95 16,661 ms, exactly as reported on 2026-12-11. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 5 00:00 PST → Dec 12 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-05 → 2026-12-11 PT
Primary definition: 110 sessions → 24 camera opens → 11 optimize starts → 10 successes.
Conversions: sessions→camera 21.8% (24/110), camera→optimize-start 45.8% (11/24), start→success n/a (10 successes vs 11 starts — independent stage counts, not a same-session chain; starts by version = v1.8 10 sessions / 24 events, NULL 1 session / 1 event). ao_tap: 11 sessions / 25 events.
Daily distinct sessions (PT): Dec 5: 23, 6: 12, 7: 5, 8: 21, 9: 17, 10: 15, 11: 17.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=23 latency-bearing events (of 24 success events), median 578 ms, p95 16,661 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 10 sessions (24 events)
- paywall_view: 7 sessions (9 events) — success→paywall 70.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/7) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 15 events / 12 sessions.
Supporting (distinct sessions / events): paywall_trigger 7 / 9, paywall_plan_select 0 / 0, purchase_start 0 / 0, checkout_redirect 0 / 0, paywall_dismiss 6 / 7, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-12 (through ~17:22 PST)
6 sessions → 1 camera open → 0 optimize starts → 0 successes. Conversions: sessions→camera 16.7% (1/6, partial day, small n). Revenue today: paywall_view 0 sessions, paywall_trigger 0, paywall_plan_select 0, purchase_start 0, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 0 sessions / 0 events.

### Verdict
Silent run. sessions→camera 21.8% vs last reported 61.6% (Nov 1–7) is -39.8pp, but vs the operational baseline 40.1% it is only -18.3pp — under the 20pp threshold, and that comparison remains not like-for-like after the 2026-10-20 app-filter correction (the speaking rule requires ≥20pp vs BOTH the baseline and the last reported figures). camera→optimize-start (45.8%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Figures recorded only; last reported figures unchanged.
## Daily run 2026-12-13

Method: all counts filtered app='photo-recipes' (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 5–11 PT distinct sessions 110 with stages 24 camera / 11 starts / 10 successes, and that window's success latency n=23, median 578 ms / p95 16,661 ms, exactly as reported on 2026-12-12. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 6 00:00 PST → Dec 13 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-06 → 2026-12-12 PT
Primary definition: 112 sessions → 21 camera opens → 10 optimize starts → 10 successes.
Conversions: sessions→camera 18.8% (21/112), camera→optimize-start 47.6% (10/21), start→success n/a (10 successes vs 10 starts — independent stage counts, not a same-session chain; starts by version = v1.8 9 sessions / 23 events, NULL 1 session / 1 event). ao_tap: 9 sessions / 21 events.
Daily distinct sessions (PT): Dec 6: 12, 7: 5, 8: 21, 9: 17, 10: 15, 11: 17, 12: 25.
Success latency (auto_optimize_success latency_ms, trailing 7 days): n=23 latency-bearing events (of 24 success events), median 578 ms, p95 13,215 ms (nearest-rank).

### Revenue — same window, independent stage counts
- auto_optimize_success: 10 sessions (24 events)
- paywall_view: 6 sessions (8 events) — success→paywall 60.0%
- trial_start: 0 sessions, 0 events in this window — no new trial sessions; all-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08). One-time exception (a) already fired and was reported 2026-11-08 — do NOT re-announce.
- purchase_success: 0 sessions (0 events) — paywall_view→purchase_success 0.0% (0/6) vs revenue baseline 2.9% (2/69), -2.9pp. Not exception (b) (0 < 5). All-time ProTune purchase_success = 16 events / 13 sessions at run time (the 16th event / 13th session is today's Dec 13 purchase, outside this window — see below).
Supporting (distinct sessions / events): paywall_trigger 6 / 8, paywall_plan_select 0 / 0, purchase_start 0 / 0, checkout_redirect 0 / 0, paywall_dismiss 5 / 6, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.

### Today PT so far — 2026-12-13 (through ~17:22 PST)
5 sessions → 4 camera opens → 2 optimize starts → 2 successes. Conversions: sessions→camera 80.0% (4/5, partial day, small n). Revenue today: paywall_view 1 session, paywall_trigger 1, paywall_plan_select 1, purchase_start 1, paywall_dismiss 0, checkout_redirect 0, trial_start 0, purchase_success 1 (yearly/storekit, v1.8, iOS). ao_tap 2 sessions / 3 events.

### Verdict
ALERT — speaking rule fires. sessions→camera 18.8% (21/112) vs last reported 61.6% (Nov 1–7) is -42.8pp, and vs the operational baseline 40.1% it is -21.3pp — ≥20pp vs BOTH, with denominator 112 ≥10. This is the first window where the sessions→camera decline clears both legs of the threshold (on 2026-12-12 it was -18.3pp vs baseline, under the threshold). Note the baseline comparison remains not strictly like-for-like after the 2026-10-20 app-filter correction, but the decline is also visible within the recent like-for-like series itself (73.7% on Dec 2's window → 21.8% on Dec 12's window → 18.8% now), driven by a surge in sessions that never open the camera (daily sessions rose, e.g. Dec 12: 25, while camera opens stayed low). camera→optimize-start (47.6%) reflects the known, already-reported instrumentation break and its continuing recovery, not a new genuine stage movement. Revenue: paywall_view→purchase_success -2.9pp vs baseline — under threshold. Neither one-time exception fires anew (no new trial_start sessions since the two already reported 2026-11-08; trailing-7 purchase_success sessions 0 < 5). Last reported figures update to: sessions→camera 18.8% (21/112, Dec 6–12 PT).
## Daily run 2026-12-13 — addendum: funnel definition change (platform split)

Definition change (owner direction, 2026-12-13): effective with this entry, the canonical ProTune funnel is computed per platform, and docs/telemetry-funnels.md is amended accordingly. The iOS funnel is the headline funnel; the web funnel is reported separately alongside it; the blended (all-platform) rate is retained only as a continuity line and is NOT alarm-bearing. This is a reporting/definition change only — no iOS app change, and no change to the stage definitions, the distinct-session_id unit, the PT calendar windows, or the SELECT-only rule.

Cause, in one line: the Dec 6–12 blended decline was a denominator mix change — crawler traffic, chiefly Meta's meta-webindexer rendering the recipe pages (confirmed by user-agent in the server access logs), inflated web sessions from 2026-12-04; the iOS funnel never dropped. (Full evaluation recorded 2026-12-13: funnel-evaluation-2026-12-13.md in the ProTune funnel goal records.)

### Current window restated per platform — 2026-12-06 → 2026-12-12 PT
Same canonical method as today's daily run above, with the platform predicate added:
- iOS (headline): 14 sessions → 13 camera opens → 9 optimize starts → 9 successes. Conversions: sessions→camera 92.9% (13/14), camera→optimize-start 69.2% (9/13).
- Web: 98 sessions → 8 camera opens. Conversions: sessions→camera 8.2% (8/98).
- Blended (continuity only, NOT alarm-bearing): 112 sessions → 21 camera opens — sessions→camera 18.8% (21/112), as reported in today's daily run above.

### Verdict
The ALERT in today's daily run above is resolved as a traffic-mix artifact, not a product regression: under the amended definition the blended rate does not fire the speaking rule, and the headline (iOS) sessions→camera rate is in line with its baseline behaviour. Last reported figures update to: headline (iOS) sessions→camera 92.9% (13/14, Dec 6–12 PT); the blended 18.8% (21/112) is retained as a continuity line only.
## Daily run 2026-12-14

Method: all counts filtered app='photo-recipes', computed PER PLATFORM (platform split per the 2026-12-13 definition change; iOS is the headline funnel, web reported separately, blended is a continuity line only and is NOT alarm-bearing) (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 6–12 PT blended distinct sessions 112 with stages 21 camera / 10 starts / 10 successes, per platform iOS 14 / 13 / 9 / 9 and web 98 / 8 / 1 / 1, and that window's success latency n=23, median 578 ms / p95 13,215 ms, exactly as reported on 2026-12-13 (including the platform-split addendum). Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 7 00:00 PST → Dec 14 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-07 → 2026-12-13 PT

#### iOS (headline)
17 sessions → 15 camera opens → 9 optimize starts → 9 successes.
Conversions: sessions→camera 88.2% (15/17), camera→optimize-start 60.0% (9/15), start→success n/a (9 successes vs 9 starts — independent stage counts, not a same-session chain; starts by version = v1.8 9 sessions / 15 events, the only iOS version emitting starts in this window). ao_tap: 8 sessions / 12 events.
Daily distinct sessions (PT, iOS): Dec 7: 2, 8: 5, 9: 1, 10: 0, 11: 1, 12: 1, 13: 7.
Success latency (auto_optimize_success latency_ms, trailing 7 days, iOS): n=14 latency-bearing events (of 14 iOS success events), median 984.5 ms, p95 21,015 ms (nearest-rank).

#### Web
98 sessions → 8 camera opens → 1 optimize start → 1 success.
Conversions: sessions→camera 8.2% (8/98), camera→optimize-start 12.5% (1/8), start→success n/a (1 success vs 1 start — independent stage counts, not a same-session chain; the web start carries a NULL app_version, 1 session / 1 event). ao_tap: 0 sessions / 0 events.
Daily distinct sessions (PT, web): Dec 7: 3, 8: 16, 9: 16, 10: 15, 11: 16, 12: 24, 13: 8.
Success latency (web): 1 success event, 0 latency-bearing events — no median/p95 reported (n does not support it).

#### Blended (continuity only, NOT alarm-bearing)
115 sessions → 23 camera opens → 10 optimize starts → 10 successes. Conversions: sessions→camera 20.0% (23/115), camera→optimize-start 43.5% (10/23).
Daily distinct sessions (PT, blended): Dec 7: 5, 8: 21, 9: 17, 10: 15, 11: 17, 12: 25, 13: 15.
Success latency (blended): n=14 latency-bearing events (of 15 success events), median 984.5 ms, p95 21,015 ms (nearest-rank) — identical to iOS, as all latency-bearing successes were iOS.

### Revenue — same window, independent stage counts, per platform
iOS:
- auto_optimize_success: 9 sessions (14 events)
- paywall_view: 6 sessions (6 events) — success→paywall 66.7%
- trial_start: 0 sessions, 0 events
- purchase_success: 1 session (1 event; Dec 13 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 16.7% (1/6). Not exception (b) (1 < 5).
Supporting (iOS, distinct sessions / events): paywall_trigger 6 / 6, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 4 / 4, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.
Web:
- auto_optimize_success: 1 session (1 event)
- paywall_view: 0 sessions, trial_start: 0 sessions, purchase_success: 0 sessions. Supporting (web): all listed supporting stages 0 sessions / 0 events.
Blended (continuity): paywall_view 6 sessions (6 events), trial_start 0, purchase_success 1 session (1 event) — paywall_view→purchase_success 16.7% (1/6) vs revenue baseline 2.9% (2/69), +13.8pp. All-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08; one-time exception (a) already fired — do NOT re-announce). All-time ProTune purchase_success = 16 events / 13 sessions.

### Today PT so far — 2026-12-14 (through ~17:22 PST)
iOS (headline): 2 sessions → 2 camera opens → 1 optimize start → 1 success. Conversions: sessions→camera 100.0% (2/2, partial day, small n). Revenue today (iOS): paywall_view 1 session, paywall_trigger 1, paywall_plan_select 0, purchase_start 0, paywall_dismiss 1, checkout_redirect 0, trial_start 0, purchase_success 0. ao_tap 1 session / 2 events.
Web: 19 sessions → 1 camera open → 0 optimize starts → 0 successes. Conversions: sessions→camera 5.3% (1/19, partial day). Revenue today (web): all listed revenue/supporting stages 0. ao_tap 0 sessions / 0 events.
Blended (continuity only): 21 sessions → 3 camera opens → 1 optimize start → 1 success; sessions→camera 14.3% (3/21, partial day).

### Verdict
Silent run. Headline (iOS) sessions→camera 88.2% (15/17) vs last reported headline figure 92.9% (13/14, Dec 6–12 PT, set 2026-12-13) is -4.7pp — under the 20pp threshold, with denominator 17 ≥10; no ≥20pp move vs both the operational baseline and the last reported figures on any headline stage. Web-funnel movements are not alarm-bearing (crawler traffic, chiefly Meta's meta-webindexer, inflates web sessions). Neither one-time exception fires anew (no new trial_start sessions; trailing-7 purchase_success sessions 1 < 5, counted per the blended revenue total and 1 on iOS / 0 on web). Figures recorded only; last reported figures unchanged (headline iOS sessions→camera 92.9%).
## Daily run 2026-12-15

Method: all counts filtered app='photo-recipes', computed PER PLATFORM (platform split per the 2026-12-13 definition change; iOS is the headline funnel, web reported separately, blended is a continuity line only and is NOT alarm-bearing) (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 7–13 PT blended distinct sessions 115 with stages 23 camera / 10 starts / 10 successes, per platform iOS 17 / 15 / 9 / 9 and web 98 / 8 / 1 / 1, and that window's success latency n=14, median 984.5 ms / p95 21,015 ms, exactly as reported on 2026-12-14. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 8 00:00 PST → Dec 15 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-08 → 2026-12-14 PT

#### iOS (headline)
17 sessions → 16 camera opens → 10 optimize starts → 10 successes.
Conversions: sessions→camera 94.1% (16/17), camera→optimize-start 62.5% (10/16), start→success n/a (10 successes vs 10 starts — independent stage counts, not a same-session chain; starts by version = v1.8 10 sessions / 17 events, the only iOS version emitting starts in this window). ao_tap: 9 sessions / 14 events.
Daily distinct sessions (PT, iOS): Dec 8: 5, 9: 1, 10: 0, 11: 1, 12: 1, 13: 7, 14: 2.
Success latency (auto_optimize_success latency_ms, trailing 7 days, iOS): n=16 latency-bearing events (of 16 iOS success events), median 904 ms, p95 21,015 ms (nearest-rank).

#### Web
115 sessions → 8 camera opens → 0 optimize starts → 0 successes.
Conversions: sessions→camera 7.0% (8/115), camera→optimize-start 0.0% (0/8), start→success n/a (0 successes vs 0 starts — independent stage counts, not a same-session chain). ao_tap: 0 sessions / 0 events.
Daily distinct sessions (PT, web): Dec 8: 16, 9: 16, 10: 15, 11: 16, 12: 24, 13: 8, 14: 20.
Success latency (web): 0 success events — no median/p95 reported (n does not support it).

#### Blended (continuity only, NOT alarm-bearing)
132 sessions → 24 camera opens → 10 optimize starts → 10 successes. Conversions: sessions→camera 18.2% (24/132), camera→optimize-start 41.7% (10/24).
Daily distinct sessions (PT, blended): Dec 8: 21, 9: 17, 10: 15, 11: 17, 12: 25, 13: 15, 14: 22.
Success latency (blended): n=16 latency-bearing events (of 16 success events), median 904 ms, p95 21,015 ms (nearest-rank) — identical to iOS, as all latency-bearing successes were iOS.

### Revenue — same window, independent stage counts, per platform
iOS:
- auto_optimize_success: 10 sessions (16 events)
- paywall_view: 7 sessions (7 events) — success→paywall 70.0%
- trial_start: 0 sessions, 0 events
- purchase_success: 1 session (1 event; Dec 13 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 14.3% (1/7). Not exception (b) (1 < 5).
Supporting (iOS, distinct sessions / events): paywall_trigger 7 / 7, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 5 / 5, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.
Web:
- auto_optimize_success: 0 sessions (0 events)
- paywall_view: 0 sessions, trial_start: 0 sessions, purchase_success: 0 sessions. Supporting (web): all listed supporting stages 0 sessions / 0 events.
Blended (continuity): paywall_view 7 sessions (7 events), trial_start 0, purchase_success 1 session (1 event) — paywall_view→purchase_success 14.3% (1/7) vs revenue baseline 2.9% (2/69), +11.4pp. All-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08; one-time exception (a) already fired — do NOT re-announce). All-time ProTune purchase_success = 16 events / 13 sessions.

### Today PT so far — 2026-12-15 (through ~17:22 PST)
iOS (headline): 0 sessions → 0 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera n/a (0/0, partial day, no iOS sessions yet). Revenue today (iOS): all listed revenue/supporting stages 0. ao_tap 0 sessions / 0 events.
Web: 1 session → 0 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera 0.0% (0/1, partial day). Revenue today (web): all listed revenue/supporting stages 0. ao_tap 0 sessions / 0 events.
Blended (continuity only): 1 session → 0 camera opens → 0 optimize starts → 0 successes; sessions→camera 0.0% (0/1, partial day).

### Verdict
Silent run. Headline (iOS) sessions→camera 94.1% (16/17) vs last reported headline figure 92.9% (13/14, Dec 6–12 PT, set 2026-12-13) is +1.2pp — under the 20pp threshold, with denominator 17 ≥10; no ≥20pp move vs both the operational baseline and the last reported figures on any headline stage. Web-funnel movements are not alarm-bearing (crawler traffic, chiefly Meta's meta-webindexer, inflates web sessions). Neither one-time exception fires anew (no new trial_start sessions; trailing-7 purchase_success sessions 1 < 5, counted per the blended revenue total and 1 on iOS / 0 on web). Figures recorded only; last reported figures unchanged (headline iOS sessions→camera 92.9%).
## Daily run 2026-12-16

Method: all counts filtered app='photo-recipes', computed PER PLATFORM (platform split per the 2026-12-13 definition change; iOS is the headline funnel, web reported separately, blended is a continuity line only and is NOT alarm-bearing) (SELECT only, SSH CONNECT-proxy route). Validation: this run's queries reproduced the prior window exactly — Dec 8–14 PT blended distinct sessions 132 with stages 24 camera / 10 starts / 10 successes, per platform iOS 17 / 16 / 10 / 10 and web 115 / 8 / 0 / 0, and that window's success latency n=16, median 904 ms / p95 21,015 ms, exactly as reported on 2026-12-15. Note: DST ended 2026-11-01 (PDT→PST); window boundaries used true PT midnights (Dec 9 00:00 PST → Dec 16 00:00 PST), with DST-aware PT dates for daily grouping.

### Trailing 7 complete days — window 2026-12-09 → 2026-12-15 PT

#### iOS (headline)
12 sessions → 11 camera opens → 7 optimize starts → 7 successes.
Conversions: sessions→camera 91.7% (11/12), camera→optimize-start 63.6% (7/11), start→success n/a (7 successes vs 7 starts — independent stage counts, not a same-session chain; starts by version = v1.8 7 sessions / 13 events, the only iOS version emitting starts in this window). ao_tap: 6 sessions / 10 events.
Daily distinct sessions (PT, iOS): Dec 9: 1, 10: 0, 11: 1, 12: 1, 13: 7, 14: 2, 15: 0.
Success latency (auto_optimize_success latency_ms, trailing 7 days, iOS): n=12 latency-bearing events (of 12 iOS success events), median 916.5 ms, p95 21,015 ms (nearest-rank).

#### Web
100 sessions → 7 camera opens → 0 optimize starts → 0 successes.
Conversions: sessions→camera 7.0% (7/100), camera→optimize-start 0.0% (0/7), start→success n/a (0 successes vs 0 starts — independent stage counts, not a same-session chain). ao_tap: 0 sessions / 0 events.
Daily distinct sessions (PT, web): Dec 9: 16, 10: 15, 11: 16, 12: 24, 13: 8, 14: 20, 15: 1.
Success latency (web): 0 success events — no median/p95 reported (n does not support it).

#### Blended (continuity only, NOT alarm-bearing)
112 sessions → 18 camera opens → 7 optimize starts → 7 successes. Conversions: sessions→camera 16.1% (18/112), camera→optimize-start 38.9% (7/18).
Daily distinct sessions (PT, blended): Dec 9: 17, 10: 15, 11: 17, 12: 25, 13: 15, 14: 22, 15: 1.
Success latency (blended): n=12 latency-bearing events (of 12 success events), median 916.5 ms, p95 21,015 ms (nearest-rank) — identical to iOS, as all latency-bearing successes were iOS.

### Revenue — same window, independent stage counts, per platform
iOS:
- auto_optimize_success: 7 sessions (12 events)
- paywall_view: 4 sessions (4 events) — success→paywall 57.1%
- trial_start: 0 sessions, 0 events
- purchase_success: 1 session (1 event; Dec 13 PT yearly/storekit v1.8 iOS) — paywall_view→purchase_success 25.0% (1/4). Not exception (b) (1 < 5).
Supporting (iOS, distinct sessions / events): paywall_trigger 4 / 4, paywall_plan_select 1 / 1, purchase_start 1 / 1, checkout_redirect 0 / 0, paywall_dismiss 3 / 3, purchase_restore 0 / 0, purchase_cancelled 0 / 0, purchase_pending 0, purchase_failed 0, purchase_fail 0.
Web:
- auto_optimize_success: 0 sessions (0 events)
- paywall_view: 0 sessions, trial_start: 0 sessions, purchase_success: 0 sessions. Supporting (web): all listed supporting stages 0 sessions / 0 events.
Blended (continuity): paywall_view 4 sessions (4 events), trial_start 0, purchase_success 1 session (1 event) — paywall_view→purchase_success 25.0% (1/4) vs revenue baseline 2.9% (2/69), +22.1pp. All-time trial_start unchanged at 5 events / 2 sessions (the two Nov 7 PT yearly/stripe/web sessions already reported 2026-11-08; one-time exception (a) already fired — do NOT re-announce). All-time ProTune purchase_success = 16 events / 13 sessions.

### Today PT so far — 2026-12-16 (through ~17:22 PST)
iOS (headline): 0 sessions → 0 camera opens → 0 optimize starts → 0 successes. Conversions: sessions→camera n/a (0/0, partial day, no iOS sessions yet). Revenue today (iOS): all listed revenue/supporting stages 0. ao_tap 0 sessions / 0 events.
Web: 16 sessions → 1 camera open → 0 optimize starts → 0 successes. Conversions: sessions→camera 6.3% (1/16, partial day). Revenue today (web): all listed revenue/supporting stages 0. ao_tap 0 sessions / 0 events.
Blended (continuity only): 16 sessions → 1 camera open → 0 optimize starts → 0 successes; sessions→camera 6.3% (1/16, partial day).

### Verdict
Silent run. Headline (iOS) sessions→camera 91.7% (11/12) vs last reported headline figure 92.9% (13/14, Dec 6–12 PT, set 2026-12-13) is -1.2pp — under the 20pp threshold, with denominator 12 ≥10; no ≥20pp move vs both the operational baseline and the last reported figures on any headline stage. Web-funnel movements are not alarm-bearing (crawler traffic, chiefly Meta's meta-webindexer, inflates web sessions). Neither one-time exception fires anew (no new trial_start sessions; trailing-7 purchase_success sessions 1 < 5, counted per the blended revenue total and 1 on iOS / 0 on web). Figures recorded only; last reported figures unchanged (headline iOS sessions→camera 92.9%).
