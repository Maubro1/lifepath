# Project state

Last updated: 2026-12-25 (update this line and the sections below whenever the handoff is refreshed).

## Open after v0.9.31
- Three false swings remain in the December diary (cell positions in a train that stopped; two bad fixes before a departure; a precise-looking wrong fix). Raising the weight floor of cell positions (hAcc/16, hAcc/8) removed none of them; no general rule found.
- Steps per half minute are not stored, so a rebuild of trips older than 7 days loses their help. Storing them would fix that for later rebuilds.
- A clock already wrong at launch, or wrong for over an hour, still stores wrong times.
- The charging background run never appears in 14 days of log; cause unknown.

## Released (installable from GitHub Releases, all pre-releases)

| Version | What it adds |
|---|---|
| v0.0.1 / v0.0.2 | Stage 0: proved the €0 route (GitHub Actions builds an unsigned IPA; SideStore installs and refreshes it; data survives updates; updates don't use SideStore app IDs). |
| v0.1.0-preview.1 / .2 | Stage 1: the recorder. IMM Kalman filter with Doppler, motion engine (moving/settling/still, wander backoff, fidget-proof wakes, tunnels, indoor fallback), deep-sleep automatic mix (thermal fair only counts off the charger), diary, status box, health report, onboarding, SideStore reminder. |
| v0.2.0-preview.1 | Stage 2a: map tab (lines by date or speed, time filters, satellite, heat map, rest dots, locate-me), offline RTS trip smoothing (open or charging only). |
| v0.2.1-preview.1 | Life-long map: per-trip level-of-detail line cache; every trip shown at every zoom; chunked reads instead of any cap; heat and rest dots from all points. |
| v0.9.31-preview.1 | **Regression of v0.9.30:** `repairRests` moves a rest but keeps its raw position, and trips are smoothed from raw ones, so a trip ending at a moved rest got a straight line to the wrong town. `Trips.split` ends a trip at the corrected position; smoother v4 redraws all history once, also on phones that ran v0.9.30. Found by drawing the whole backup: check lines against the trip's own precise fixes after any change to stored points (vertices over 100 m from them: 29 trips before, 0 after). |
| v0.9.30-preview.1 | Accuracy round 3 (three testers on the December backup; replaces v0.9.29, whose build was cancelled). **GPS loop:** a place had learned a second spot in another town from false rests; `Places.region` stays within 1 km of the pin, `RestCheck` + `Diary.repairRests` correct the stored rests once (1,930 moved, 15 removed; trips 1,379 to 428) and relearn places, names kept. **Cause of the false rests:** the phone's clock set a day ahead and back; `SafeClock` compares it with `ContinuousClock` and follows a change only after an hour. **Matching stuck:** borders were fetched before matching; now last. Steps saved before downloads (iOS keeps 7 days). Rebuilds resume at the last journey. **Borders:** `out tags geom` returned no shapes, so no city percentage ever filled; `out geom`, tiles asked again (v15). **Wandering lines:** smoother v3 draws an unproven detour straight (needs speed, steps, walking or a precise fix), matcher v5 puts no street along a jump: drawn swings since 15 Dec 22 to 12, false ones 10 to 3. Replay 11-25 Dec: false wakes 713 to 5, GPS 72 h to 51 h. |
| v0.9.29-preview.1 | Accuracy round 2 (four testers on the owner's backup of 30 Nov). **Late train starts:** the recorder rested on the platform, spot checks found no GPS under the roof, and cell positions (claimed 1414 m, usually under 100 m off) only woke it 1.4-2.4 km on: at most 250 m of a claimed error counts now, stations (34,464 in Europe, bundled `Stations.bin`, 400 m, also from vague positions) keep it recording however long the wait (not at long-stay places or 01:00-05:30), no rest on one precise fix in a moving train nor back at the station it left. Replay of 14-30 Nov: wrong rests 21 -> 0; with a third of fixes and minutes of signal removed no ride rests wrongly, only a few walks after 5 min without any signal. **Rides:** 24 of 24 rail rides get the right stations offline (13 before); crash in `Trips.rides` (fast, slower without a stop, fast) fixed; missing rail lines asked for per whole ride (`askRides`). **Lines:** matcher v4 follows the route through corners, keeps unmapped short cuts at the fixes; journeys saved whole; saved and live line join; tips of sharp turns kept. **Matching:** per trip, newest first, failures retried. Reviewed independently; its three findings fixed (a wait under a station roof after a vague-only ride rested after 29 min; jumping cell positions indoors woke GPS all day; a stopped run could skip linking a ride). Map servers: overpass.private.coffee and overpass-api.de only (mail.ru belongs to VK, removed on 25 Dec). Open: iOS sometimes ends the app at rest (4 unexplained in two weeks); planned: log the reason, fill the missed start from step history. |
| v0.9.28-preview.1 | Backup map servers: every Overpass request tries overpass-api.de, maps.mail.ru, kumi.systems and private.coffee in turn (30 Nov test: only mail.ru answered, 12 s) from the last that answered; a piece every server refuses is skipped for the run (trip redone next run), downloads pause only after 3 such pieces. Owner backup 30 Nov 17:04: matching stuck at 17 Nov 13:07 for days because overpass-api.de answered "at capacity" (502 in 0.7 s, reproduced from the PC); 55 tiles stored, backoff at 30 min, 55 tiles were all the phone had (later found: many later rides did have their rails; a ride whose request failed was never retried). |
| v0.9.27-preview.1 | Street matching logs "streets stopped at <cursor>" when the app leaves the screen; the charging background run asks for network. Owner health report 30 Nov: no streets run ever finished after 0.9.24 (app open seconds at a time, re-match restarted at 0), so old rides stay unsnapped until matching gets time. |
| v0.9.26-preview.1 | Street lines smooth again without leaving the road: straight between points with corners rounded by arcs of at most 12 pt (stays within 5 pt of the points); plain straight lines looked jagged. |
| v0.9.25-preview.1 | Line shadow stronger (1.5 pt down, 2 pt blur, 50% light / 85% dark): v0.9.24's was invisible on the dark map. |
| v0.9.24-preview.1 | Train rides: recording goes on at mapped train stations (not at pins) however long the wait; `Trips.rides` cuts a run into walk / ride / walk by speed (>40 km/h for 2+ min, cut at the last walking-pace point before and the first after; a walk is cut off only if it goes 150 m at under 25 km/h top). Cache v8 + modes v6 redo all history with a progress bar on the map. Street lines straight between points (the Catmull-Rom curve bulged >10 m off the road in 38 of 99 trips) with a soft drop shadow instead of the outline. Export writes the cleaned lines (trip start/end times only, no invented point times). Heat growth capped at country zoom (0.8). Custom range and export dates limited to first recording..today. |
| v0.9.23-preview.1 | Heat lines grow again past region zoom (from 150 m per point, square-root curve, up to 1.2x street width), so a country view stays visible. |
| v0.9.22-preview.1 | Heat blur is one Gaussian whose width follows the zoom smoothly (no step from three passes to one). Lines left as they are: smooth widths during a pinch would need MapKit's built-in renderers (vectors since iOS 13, per WWDC19 236), giving up the custom renderer's stable, flicker-free, per-segment-coloured lines for an undocumented gain; owner said to leave it if it can't be done reliably. |
| v0.9.21-preview.1 | Heat map thinner zoomed out: stroke width 4 to 2 buffer px and three blurs to one as you zoom out (same zoom curve as the lines), place glows shrink with it, counts kept true by a matching gain. |
| v0.9.20-preview.1 | No per-tile route downloads any more (central Utrecht's 138-route request kept failing and held the matching cursor): train, tram, bus and boat rides ask for the routes near both their ends; rough fixes need a 300 m strip of tiles instead of 1.5 km. Still open: keep extremely short trips out of pins. |
| v0.9.19-preview.1 | Train and tram rides no route explains ask Overpass for the rail routes within 300 m of both platform ends (one small request per ride, no tiles needed; tested: Rotterdam CS-Utrecht CS gives 10 routes, 2.8 MB); routes saved without a tile. CI not yet checked. Still open: tile downloads keep stalling the cursor (route-per-tile requests; rough 1.5 km tile radius); keep extremely short trips out of pins. |
| v0.9.18-preview.1 | Drawn lines drop out-and-back jumps (a run of up to 4 vertices more than 25 m out whose next vertex is back within 20 m; 35 in the owner's drawn lines since 21 Nov, mostly trip ends wandering at home). Trip-line cache v7. Still open from the spikes item: keep extremely short trips out of pins (owner's refinement). |
| v0.9.17-preview.1 | Save extra battery switches on by itself from 01:00 to 05:30 while resting at a pinned place (deep sleep reason "night"). |
| v0.9.16-preview.1 | A "Pause" switch at the top of Settings stops all tracking (GPS, keep-alive, significant-change and visit monitoring, engine inputs); status reads "Paused"; paused time is a gap. |
| v0.9.15-preview.1 | Train rides snap to their route again (root causes found on the owner's Rotterdam-Utrecht ride: rides anchored at the platform fixes up to 30 min around the trip; fixes inside the end stations no longer outvote the track; matcher takes the nearest point of the 8 nearest ways, not 8 segments of one way; bad fixes on rails are skipped). Matcher v3 re-matches history once. Settings in plain words; backup shows progress and real errors; lines thinner zoomed out. Open: Overpass load (88 tiles per ride, public servers at capacity) slows matching; backup Files error not reproduced yet. |
| v0.9.14-preview.1 | Train and boat rides clear a 6 m fog band along their line like other rides, no gaps (owner, 23 Nov). |
| v0.9.13-preview.1 | Trip-line rebuilds replace lines in place (old line stays drawn until its trip is saved again; stale lines between trips and after the last go), so the map never empties during a rebuild. |
| v0.9.12-preview.1 | Fog and Heat follow the Show period like Streets (owner, 23 Nov). Open: should trains clear fog along the track (now only station circles)? Next: rebuild trip lines in place instead of clearing the cache first. |
| v0.9.11-preview.1 | Closed ways (roundabouts, pond paths) are drawn the way round the fixes follow (one-way: forward; no fixes: shorter); 4 matched stretches in the owner's history went the long way round (16 Nov roundabout). Trip-line cache v6. |
| v0.9.10-preview.1 | Fog pockets fill at every zoom: trips and pockets are read over at least 3 km around the view, so a pocket past the screen edge stays filled when zoomed in; no zoomed-out cut-off. |
| v0.9.9-preview.1 | A pin shows "Days visited": different local days a visit touched (a night counts both days, two visits on a day once). The map's "Show" period and custom dates are remembered (first launch: All); export format and "All history" too. Colour stays "One colour" by default. |
| v0.9.8-preview.1 | The top-speed choice (under / from 40 km/h) applies to lines, Fog and Heat; its toggles are always in the layers panel. Owner data: no trip between 29.8 and 50.8 km/h top speed in 8 days, so 40 sits in the gap. |
| v0.9.7-preview.1 | No spikes from lone rough fixes: trip lines draw rough fixes at their smoothed position (a "2 km" fix on 21 Nov drew a 700 m spike in a tram ride). Trip-line cache v5. |
| v0.9.6-preview.1 | Street matching works again (a transit stretch and the matcher's own both saved as seq 0 made every run fail from 19 Nov; the week since is matched on the next open/charge); pottering is no trip (a run between two rests at one spot that never leaves it: 129 of the owner's 224 trips, mostly night wake-ups at home); top speed falls back to positions when iOS gives no Doppler; age colours mustard to navy in Oklab with an age bar; fog clears closed pockets narrower than a walk's band; rest dots removed; speed toggles flip instead of greying out. Trip-line cache v4. |
| v0.9.5-preview.1 | Accuracy round 1 (report `reports/LifePath tracking accuracy.md`): tests use phone-like drifting error (new bars live 6.0 m, smoothed 5.8 m, corner 11.5 m); iOS speed/course accuracy can only widen the Doppler noise; a 65 m Wi-Fi fix counts as rough; keep-alive asks for the recorder's activity type; health report shows iOS speed/direction accuracy and walks against their matched street. Layers panel: under "By speed", show trips with top speed under 40 km/h and/or 40 km/h and over (top speed = fastest held for 15 s; per trip); trip-line cache rebuilt once (v3). Backup of v0.9.4: tag `backup/before-accuracy-2026-11-23` and `handoff/private/backups/`. |
| v0.9.4-preview.1 | Lines no longer vanish while panning: the map margin (for the Apple logo) was re-set on every update because iOS reports it with the safe area added, which re-laid out, reloaded and redrew the map nonstop; All-time line ages start at the diary's first trip, so a pan no longer re-keys every line. |
| v0.9.3-preview.1 | Rides anchored to where you stood before and after (platform waits up to 90 min), single rides through the same check; crash on rides from a line's first stop fixed; walks next to rides keep their street snap; lines by speed again (log scale, km/h legend, no modes). |
| v0.9.2-preview.1 | Train rides linked across signal gaps and station stops (one ride, snapped station to station, rail only); Streets mode shows only the tracked lines; Apple logo above the panel; list values under their titles. |
| v0.9.1-preview.1 | Compass icon (heat glow, night and paper), day facts as a 2 x 2 grid, short durations, day keys in local time, Fog and Heat without trip lines, fainter single heat passes, deeper light fog, Save a backup fixed. |
| v0.9.0-preview.1 | Stage 7: short stops without gaps, lines that keep their shape, see-through warm fog, cumulative line heat, travel modes internal, transit snapped to OSM routes, full-screen map with glass controls, delete chosen days. |
| v0.8.0-preview.1 | Stage 6 design: two tabs (Map, You); Streets or Fog map that fills up; progress per city and neighbourhood (OSM borders); flicker-free map layers; the owner's study-page look (palette, Bricolage), appearance switch; day pages with map pictures and the day as a story. |
| v0.7.2-preview.1 | Bus rides no longer read as boat rides (rough fixes, narrow boat speed prior, missing streets). |
| v0.7.1-preview.1 | Map matching does one route search per starting point instead of one per pair (same results, about 8× less work while matching). |
| v0.7.0-preview.1 | Stage 5: Export tracks (GPX, GeoJSON, KML), Save a backup, Restore from a backup (preview, adds only, keeps a copy first, also on the first-launch page), Last backup row. |
| v0.6.0-preview.1 | Stage 4: Timeline tab (a card per day: route, distance, moving time, steps), Stats tab (where you went, on foot, Streets walked), steps kept permanently. |
| v0.5.0-preview.1 | Stages 3b + 3c: travel mode per stretch (walk, run, bike, car, bus, tram, train, boat) with a Mode colouring; trains match rail only, bikes cycle paths; Streets walked toggle and tally (20 m segments, 90% rule). |
| v0.4.0-preview.1 | Stage 3a: OpenStreetMap streets, rail and ferry downloaded along trips (only a map rectangle leaves the phone), HMM map matching, walks drawn on the street taken and train rides on the railway. |
| v0.3.1-preview.1 | Tracking under pressure: train positions kept (rough), better walking and vehicle lines, home pottering no longer keeps GPS on, battery-saving mode in trains, live steady map with dashed rough stretches. |
| v0.3.0-preview.1 | Stage 2b: learned places as pins (time-density shapes, dynamic hiding, pins per period, outlines, rename), calm resting at pins, confirmed presence for still points, Save a backup, "Not saving since" status, resume after first unlock, clearer settings, walking steps keep a resumed walk awake. |

The owner runs these on their iPhone and reports that recording works well.

## Now: v0.9.29-preview.1 released (owner said release without waiting for screenshots; fix and re-release if the checks find issues)

Accuracy round 1 and the top-speed filter shipped. Next from the report, in its order: measure first (the health report now gives iOS's speed/direction accuracy and the walks' offset from their street with a fade time; feed the measured fade time into `Drift.phone`), then the `.fitness` vs `.other` walk experiment (needs the owner's test walks), walker-tuned map matching (beta by spacing, off-network option), drift states in the smoother. Speed filter follow-ups: per stretch instead of per trip (a walk to the station currently counts with the train), and speed pedelecs (32-45 km/h) straddle the 40 km/h line. Known: km during a signal gap are not counted in the day's distance.

## Done (2026-11-30): heat map check at several zoom levels on real data (scratchpad heat_render.py / heat_cap.py); the Europe view was too big, fixed in v0.9.24.

Background: owner asked for screenshots of the heat map at various zoom levels using their backup. Never via CI (screens branch is public). Plan: a local Python recreation of HeatContent (Layers.swift: stroke width 4*k buffer px at half resolution, one Gaussian with sigma 2.45*k, k = max(thin, min(1.2, sqrt(max(mpp,150)/150)/3)) with thin = clamp(1-0.47*log10(mpp/2), 1/3, 1); count = density/pass * gain; colours via Core/Sources/Core/HeatRamp.swift, full heat at 40 passes) fed with the trip lines from the owner's backup (scratchpad c74f3db1.../data/diary2.sqlite, tripLine coords = little-endian float64 triples lat, lon, speed), rendered at street, city, region and country zoom on a plain background; images stay in the scratchpad, sent only to the owner with SendUserFile. v0.9.23 (heat grows past 150 m/pt) is building.

## Next after the usage reset (owner, 2026-11-24 evening), in this order

1. Spikes in walking lines (owner screenshots, Utrecht centre and home): single fixes jutting 30-150 m out and straight back (out-and-back), loops of a few fixes at street corners, and trip ends sticking out of the home pin. TripSmoother's spike rule only fires above a speed limit and never at a trip's first or last fix. Plan: (a) drop a run of at most 2-3 fixes that goes out more than max(25 m, 2 x hAcc) and comes back within about 30 s to within the accuracy of where it left, whatever the speed, first and last fixes included; (b) owner's refinement: keep lines out of a pin only for extremely short trips (those are most likely noise); a real trip keeps its start and end as recorded. Test on the owner's backup (scratchpad c74f3db1.../data/diary2.sqlite) before releasing.
2. Train snapping (diagnosis below): unblock downloads, one light rail-only request per ride, draw rides along the rail graph.

## Train snapping: diagnosis (2026-11-24, from the owner's backup of 22:32)

The owner sees no change in old train rides after v0.9.15. Evidence from the backup: matcherVersion 3.5.2 (re-match started) but `streetsUntil` is stuck at 16 Nov 12:40; only 35 tiles and 14 route tiles on the phone; backoff 960 s; runs log "waiting". First blocked trip 16 Nov 12:47: its tiles are there but tile (170, 2894) (Utrecht Centraal) has no routes. That tile's route index alone is 138 routes (70 bus, 64 train, 4 light rail), 4.9 MB, 44 s; the geometry request for all of them at once (`routeGeometryQuery`) times out or is refused ("at capacity"). Train rides need 58-88 full street tiles each (rough fixes give a 1.5 km tile radius) and 50-71 of them are missing. So the v0.9.15 matcher and Transit fixes (verified offline on complete data: drawn line median 0 m from the rails) never run on those rides.

Root cause: the design depends on huge, fragile downloads from one overloaded public Overpass server (88 full tiles + route geometry of every bus/train line per tile, strictly in order, one failure holds every later trip).

Planned fix (smallest that removes the dependency): (1) route/tile download failures never hold the cursor or block later trips; (2) for a train ride fetch only what it needs: one light rail-only request for the ride's box (railway ways + stations) instead of 88 full tiles and route relations; (3) draw the ride along the rail graph between the platform anchors (shortest rail path through waypoints from the smoothed line), which needs path reconstruction in RoadGraph. Keep v0.9.15's matcher/Transit fixes.

## Questions for the owner (collected overnight, 2026-11-17)

None of these block work; each has a default already built.

1. Travel mode: when you walk to a train, the switch point on the map can be up to 30 s late. Fine, or should it be sharper?
2. Travel mode: stretches LifePath isn't sure about are drawn grey. OK, or would you rather see them in the date colour?
3. Streets walked: running counts as walking; a walk within 15 m of a street (e.g. on a separately mapped sidewalk) counts for that street; motorways, service roads, sidewalks and private roads don't count as streets. Agree?
4. Streets walked: the tally (e.g. "312 of 1,840 streets") sits under the map controls until the Stats screen arrives in stage 4. OK?
5. Privacy check: LifePath now keeps your motion activity (walking, cycling, in a vehicle) in the diary for good, because iOS forgets it after 7 days. It never leaves the phone. OK?
6. Restore: restoring a backup into a diary that already has places keeps this phone's places and drops the backup's place names (a fresh install keeps everything). OK, or should names be carried over where places overlap?
7. Export (GPX, GeoJSON, KML): train stretches with only rough positions are left out, so the exported line breaks there. OK, or include them marked as approximate where the format allows?

## Owner decision on places (made 2026-11-15)

One kind of place, shown as a pin: 4 points per different day + 1 point per hour; the pin appears at 100 points. A real visit lasts at least 5 h, or at least half the median of that place's last 20 visits. Hiding is dynamic: hideAfterDays = min(730, max(180, 3 × typical gap) + 30 × min(6, years known)). A stay is a run of consecutive days touched by a real visit; a gap runs from the end of one stay to the start of the next; the typical gap is the lower median of the last 8 gaps; years known counts whole years from the first visit to the last real visit. In the owner's words: a pin stays at least 6 months after the last real visit, or three times the usual gap between stays if that is longer, plus one month per year the place has been in their life (up to 6), at most 2 years. One real visit brings it back. Nothing is deleted; past map periods show the pins of that time. No invisible places, no fading, no manual "moved away" button for now. Worked examples (all in the tests): home 8 yrs → 360 days, former home after 5 yrs → 330, school 4 yrs → 300, gym → 240, parents monthly → 360, grandparents 3×/yr → 450, holiday home yearly → 730, café → 270, internship → 180.

## Owner priority (2026-11-16): top three

Accuracy, efficiency (battery) and keeping the phone cool are the top priorities, equal to each other and above everything else. Every design and review checks them first. See the Principles section of the spec.

## Owner priority (2026-11-15)

The app and its data must survive crashes, updates and iOS kills, and the app must be well adjustable, with clear setting names and short descriptions where needed. Every review checks this.

## Stages after 2b (from the spec)

3. Streets: OSM download (automatic, owner confirmed), HMM/Viterbi map matching onto roads/rail/ferry, travel-mode classification (walk, run, bike, car, bus, tram, train, boat), Streets walked coverage (on foot only), unnamed places get street names.
4. Timeline + Stats + steps (CMPedometer days copied into the diary).
5. Export / backup / import / restore prompt (GPX, GeoJSON, KML, `.lifepath` backup; import must clear the trip-line cache).
6. Design: visual direction with the owner (they want many design questions at this stage), restyle all screens, rest dots clearly different from pins, onboarding copy (humanizer pass).

## Known follow-ups and deferred minors

See `docs/decisions/*.md` (every ruling and deferred minor per stage) and the ledger. Notable: Recorded-line mode at "All" reads all history (correct but unmeasured on the phone); still-dot cells in degrees vs heat's Mercator cells; first trip-line build is chunked monthly.

## Things only the phone can show (ask the owner for health reports)

First health reports (v0.2.1, evening of 14 Nov to 01:43 on 15 Nov): thermal nominal throughout, GPS on 0.5 h in an evening, resting 82–100% in quiet hours, spot checks every 5 min through the night, 94% of moving points within 20 m, fidget wakes returned to rest within a minute. The only two gaps (15 and 19 min) each ended at the launch of a newly installed version: a SideStore update stops the app until the owner opens it (robustness-audit item 5). Deep sleep on v0.2.1 stopped spot checks entirely; the code on `places` keeps one every 15 min.


Battery per day, warmth, wake counts per hour, spot checks per hour, gaps and their reasons, whether the 8-steps fidget threshold and the pin rules (100 points, dynamic hiding) feel right, and whether the deep-sleep keep-alive with 15-minute spot checks stays cool and battery-light overnight.

## Stage 7 requests (owner, 18 Nov 2026, after v0.8.0)
1. Travel modes are internal only: no mode colours in lines or stats. Classify from the trip's top speed (not the average) and signal; cars, buses and trains are Faraday cages (poor GPS is evidence).
2. Rounded corners. Build a way to render the app's screens off the phone so the look can be inspected; every change gets a visual check. UX first: walk the user's steps, cut what is not needed, add what is missing; native iOS, not generic.
3. Trains: a line that keeps crossing or following one railway and starts and ends at stations is a train; snap it to the railway. Same idea for tram, bus and metro. Stations worldwide, not only the Netherlands.
4. Stops are detected too quickly: standing still a few minutes must not pause tracking or leave gaps.
5. Fog must not be opaque; fog lags when panning; lines keep changing shape; simplify lines less (efficient, researched techniques).
6. Heat map: follow the shape of the lines with natural gradients, no blocks.
7. Rethink the map screen: what to show, where, and how it looks.
Research each; use proven techniques; show initiative.
