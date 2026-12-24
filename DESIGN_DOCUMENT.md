# SPAAAAAAAAAACE (The Sol Circuit) — Game Design Document & Technical Plan

## 0. Current Progress & Next Session Queue

### Completed So Far
* **Modular Part Resource System & 36-Part 4-Tier Catalog (`parts/ship_part.gd`, `hull_part.gd`, `thruster_part.gd`, `rcs_part.gd`, `ship_data.gd`):**
  * Ships are composed of swappable `Resource` pointers (`HullPart`, `ThrusterPart`, `RCSPart`, `aux_parts`) with `SizeClass` compatibility (`SMALL`, `MEDIUM`, `LARGE`, `UNIVERSAL`).
  * Full 36-part catalog across `Small`, `Medium`, and `Large` classes and Tech Tiers `T1–T4` (`Steel → Titanium → Carbon → Exotic` hulls; `Chemical → NTR → Fusion Torch → Exotic` engines; `Hydrazine → Resistojet → Plasma → Exotic` RCS) with live D-pad hot-swapping.
* **SI Component Mass, Inertia & Unified Fuel Physics (`player_ship.gd`):**
  * Total `mass` and uniform `inertia` (`I = Σ m · r²`) derived dynamically from installed `ShipPart` masses + shared `fuel_mass` tank (updating live every physics tick as propellant burns).
  * Square-cube scaling (`2/3` exponent × part `tech_thrust_multiplier`) for **both** main thrusters and symmetric RCS nozzles (equidistant at `hull.rcs_lever_arm_m`).
  * Shared propellant tank (`fuel_mass`) feeding both main engine (`thruster.specific_impulse`) and RCS nozzles (`rcs.specific_impulse`), refilled via `reset_fuel`.
  * Live top-left telemetry HUD (`TelemetryLayer`) showing Ship Name, Installed Parts `[T1–T4]` & `I_sp`, Fuel, Mass, Inertia, Turn Rate, Derived RCS Torque, Max Thrust/G, Burn Rates, Accel, Speed, and Track Type/Seed.
* **RCS Pulse-Clamping, Valve Timing & Deadband (`player_ship.gd`):**
  * Fixed the 2-frame bang-bang overshoot ghost-spin bug using time-optimal phase-plane aiming + PWM final-tick pulse clamping.
  * Added per-nozzle minimum valve on/off timers (`0.08 s` / `0.08 s`) for crisp boolean RCS plumes and a `0.025 rad` (`1.4°`) stick-aim deadband to stop analog stick noise from wasting fuel.
* **3 Swappable Ship Hulls (`hull_small/medium/large.tscn`):**
  * Visually fitted `HullCollision` reparented onto `PlayerShip`, per-hull exhaust base scaling, and live D-pad size/tier cycling.
* **True-Perspective Continuous-Depth Space Background (`background_objects.gd`):**
  * Continuous 3D distance `Z` (`2.2..110`) with toroidal wrapping, Gaussian bell-curve AntuZ meteors with size-limited structural spin (`1 / R`), Kenney X2 stations, colossal deep-space anchors (`xl` meteors & `017`/`026` megastations), and exact 3D camera-altitude projection (eliminating 2D dolly-zoom warp).
* **4-Tier Procedural Track Generator, Dynamic Mixed-Sector Tracks, Minimap & Course-Sightline Camera (`track.gd`, `minimap.gd`, `ship_camera.gd`):**
  * Asymmetric Convex Hull + Perpendicular Edge Carving generator with 4 fixed archetype tiers (`Type 1 - Speedway`, `Type 2 - Circuit`, `Type 3 - Technical`, `Type 4 - Switchback`, cycled via `new_track` / `N`) **plus** a **Dynamic Mixed-Sector Generator (`TrackType.DYNAMIC`, triggered via `new_dynamic_track` / `J`)**.
  * **Dynamic Variable-Curviness Sectors:** Rather than locking an entire circuit to one uniform turn style, walks around the track silhouette in **random-length chunks** (1–3 spans / 1–6 points per sector), rolling a fresh continuous **curviness value (`0.0` dead straight → `0.35` flowing sweeper → `0.60` S-chicane → `1.0` tight hairpin / switchback cluster)** for each chunk (including per-vertex spline handle tension). Produces memorable multi-character circuits where huge flip-and-burn straights slam directly into tight hairpin chains and back out into sweeping arcs — and lays the foundation for future career leagues to simply bias the curviness roll range rather than relying on rigid templates.
  * Tracks are saved with type & seed via `save_track` (`S`) to `user://saved_tracks.json`.
  * Top-right corner minimap (`minimap.gd`) showing track walls, start marker, and live ship chevron (flip-and-burn projection kept in code, toggled off by default).
  * 3-zone honest course-sightline camera (`ship_camera.gd`) following a heavily smoothed gentle-arc camera rail with a critically damped spring (`close_zoom = 1.50` in tight turns, `default_zoom = 1.15` normal, `wide_zoom = 0.85` on major straights).

### Thermal System, Heat Management System (HMS) & Per-Part Overheating (Implemented)
* **Design Philosophy ("Have Your Cake & Eat It Too"):**
  * The pilot reads **one clean Main Heat Gauge** (`heat_gauge.gd`) during normal flight, while under the hood **every modular ship part is thermally isolated** with its own temperature, heat tolerance, heat capacity, and dual heat inputs.
  * **No Hidden Chassis Conductivity Trap:** The chassis is *not* a thermal bottleneck. Instead, upgrading your **Heat Management System (`HeatManagementPart`)** upgrades the entire matched cooling loop together — one-way coolant plumbing (`transfer_rate_kw`), main thermal bus storage (`heat_capacity_kj`), and peak Stefan-Boltzmann `T⁴` rejection (`max_radiative_cooling_kw`). Every part does intuitively what its stat sheet says.
* **Mandatory Core Flight Part — Heat Management System (`parts/hms_part.gd`, 12-Part Catalog):**
  * Every ship equips a dedicated `HeatManagementPart` (`installed_hms` on `PlayerShip` / `hms` on `ShipData`), scaled across `Small / Medium / Large` × `T1–T4` (`Pumped-Fluid Radiators → Titanium Heat-Pipe Fins → Carbon-Carbon Radiator Fins → Magnetic Droplet Curtain`), mounted symmetrically across `AuxMountPort` / `AuxMountStarboard` so mass adds real radial inertia without offsetting Center of Mass.
  * Flying "naked" (`installed_hms = null`) is physically valid and sheds real HMS mass, but leaves `transfer_rate_kw = 0` so uncooled thrust/Overburn cooks the Main Engine to failure in ~3 seconds of Overburn.
  * **Future Active HMS Variants:** Flush armored **Expendable Thermal Slug / Phase-Change Ejector** HMS units (shedding real mass on ejection) and **Open-Cycle Cryo-Venting** (boiling race propellant for emergency dumps) plug directly into the same `HeatManagementPart` slot.
* **Per-Part Thermal Isolation & Dual Heat Inputs (`ship_module.gd`):**
  * Parts never conduct heat backward into one another through the bus (a `600 °C` Main Engine never melts a `100 °C` Receiver).
  * Each `ShipModule` tracks:
    * `baseline_temp_c` (`20 °C`), `max_temp_c` (failure point: `Transmitter 100 °C`, `FuelTank 220 °C`, `Trusses 400 °C`, `MainEngine 600 °C`), and thin-wall thermal capacity `C_i = m_eff^(2/3) · specific_heat_kj_per_kg_c`.
    * **Natural Heat (`internal_heat_kw`):** Normal component usage (`0.2 kW` avionics idle on `Transmitter`; `normal_burn_heat_kw` or `overburn_heat_kw` on `MainEngine`).
    * **Unnatural / External Heat (`external_heat_kw`):** Incoming heat applied directly to that specific module (e.g., an enemy laser hitting that part). Both accumulate cleanly: `Q_in_i = internal_heat_kw + external_heat_kw`.
    * **HMS Plumbing Tap (`hms_tap_fraction`):** Realistic in-universe pipe sizing (`1.0` on `MainEngine`, `0.50` on `FuelTank`/`Trusses`, `0.35` on delicate low-heat `Transmitter`). Everyday heat stays far below pipe limits, while precision lasers can exploit the smaller tap on sensitive avionics.
* **4-Stage Per-Tick Solver & Closed-Form Equal-TTO Redistribution (`player_ship.gd`):**
  1. **Local Transfer Pipe Check:** Each module can push at most `pipe_cap_i = hms.transfer_rate_kw · hms_tap_fraction` into the Main Bus. Any `Q_in_i > pipe_cap_i` (e.g., `Overburn + Enemy Laser` on the engine, or flying without an HMS) immediately heats that module locally even if the Main Bus is below `100%`.
  2. **Stefan-Boltzmann `T⁴` Bus Rejection:** The Main Bus radiates continuously from `300 K → 650 K` (`Q_rad = max_radiative_cooling_kw · (T⁴ - T_amb⁴) / (T_max⁴ - T_amb⁴)`).
  3. **Normal Bus Flow (`Σ wanted_pull_i ≤ bus_accept_kw`):** The HMS absorbs 100% of every module's incoming heat (and actively cools any heated module back down toward `20 °C`), keeping all parts safe while the single HUD Heat Gauge rises smoothly.
  4. **Bus Saturated at `100%` — Closed-Form Equal-TTO Allocation:** When total heat exceeds what the Main Bus can accept, the onboard HMS computer solves for equal **Time-To-Overheat (`T`)** across all threatened parts using each part's remaining thermal headroom `H_i = (max_temp_i - temp_i) · C_i`:
     * `Q_net_i = Q_over · (H_i / Σ H_j)`, so `actual_pull_i = Q_in_i - Q_net_i`, iteratively clamped to `[0, wanted_pull_i]` (strictly one-way — never heats cold parts).
     * Automatically prioritizes low-headroom components (`100 °C` Receiver) over high-headroom components (`600 °C` Engine), maximizing total ship survival time.
* **Overburn Propulsion, Safety Interlock & Visual/Physical Meltdown:**
  * **Overburn:** Fires the main engine at `200%` thrust / `400%` fuel burn (`overburn_heat_kw`). With a standard HMS (`overburn_safety_interlock = true`), hitting `100%` Main Bus heat locks out Overburn only until bus heat cools below `25%` (normal thrust remains below the `25%` radiative equilibrium so lockout always recovers cleanly). Jailbroken/interlock-disabled HMS units or naked flights bypass lockout at the risk of melting parts.
  * **Diegetic Visual Warning & Per-Part Thermal Failure:** Hot modules glow smoothly from their base hull color toward cherry-red and incandescent orange-white directly on the ship sprite — zero HUD clutter. Hitting `max_temp_c` destroys that exact module: `Transmitter` → `SIGNAL LOST` (fatal wreck), `FuelTank` → `HULL RUPTURE` (fatal wreck), `MainEngine` → engine burnout (ship drifts on RCS only), `Truss` → thermal weld failure & detachment.
* **Future Laser Combat & Targeting Triangle:**
  * Low-tier lasers aim center-mass and act as **HMS-stressing weapons** (saturating the target's Main Bus so Overburn and precision hits break through); high-tier lasers pair with **Targeting Computers** capable of tracking delicate modules (`Transmitter`, `MainEngine`), countered by **Targeting Scramblers** (forcing locks back to center-mass) and upgraded HMS radiators/slugs.
* **Thermal HUD Gauge (`heat_gauge.gd`):**
  * GUI-movable/resizable bottom-center heat gauge showing Main Bus `0% → 100%`, shifting smoothly **yellow → orange → red**, with a `25%` safety-recovery tick and crimson pulse during lockout.

### Post-MVP Phase 1: Modular Ship Assembly, Breakapart Crash Physics & Checkpoint Respawn
* **Core 5 Visible Modular Ship Parts + Standardized `AuxMount` Sockets:**
  * Replace single-sprite placeholder ships with custom modular assemblies mounted onto a central **Chassis / Spaceframe** (`Marker2D` sockets + per-part `CollisionShape2D` shapes on `PlayerShip`):
    1. **Chassis / Spaceframe (Root):** Open orbital truss / spine / cage defining all sockets and internal Thermal Bus *(plus rare lore-variant "Earth-Salvage" clipped-wing budget airframes)*.
    2. **Propellant Tank(s):** Spherical or pill-shaped cryogenic pressure vessels near Center of Mass.
    3. **RC Receiver / Avionics Core:** Compact armored electronics box + antenna enforcing the drone's structural shock limit (e.g., `~150 G` destroys the receiver → remote link lost).
    4. **Main Thruster Assembly:** Rear propulsion bell/core (prime impact zone during late flip-and-burn wall hits).
    5. **6× RCS Thruster Pods:** Compact corner/retro blocks on lightweight outrigger struts.
    6. **Symmetric Auxiliary Hardpoints (`AuxMountPort` / `AuxMountStarboard`):** Ready for Passive Radiators (extending outward), Active Slug Ejectors (flush armored pods), Shields, Chaff, and Weapons.
* **Physics-Driven Impact G-Forces & Breakapart Debris (`_integrate_forces`):**
  * Single `RigidBody2D` during normal flight (no unstable 2D physics joints under 30 G thrust).
  * On wall contact, detect the exact struck part's `CollisionShape2D` and compute peak impact Gs.
  * Mounts/parts exceeding their G-tolerance (well above max ~30 G flight thrust) shear off or explode (e.g., tail-first crash blows rear thruster), spawning independent zero-G `RigidBody2D` debris chunks inheriting `v_part = v_ship + ω × r_part` while removing their mass from the surviving hull.
  * Exceeding the RC Receiver's G-limit (e.g. `150 G`) or losing a fatal core component triggers **DRONE LOST**.
* **Checkpoint Drone Deployment (`Blink → READY → GO!`):**
  * Wreckage continues drifting naturally in space while the camera repositions to the last cleared checkpoint (or Start line) and a fresh replacement drone blinks in with a quick `READY → GO!` lock.

### Art Direction & Visual Pipeline (2.5D Pre-Rendered Blender + Orbital Lighting)
* **Chosen Aesthetic (*ΔV: Rings of Saturn*-Style Hard-Sci-Fi 2.5D):**
  * **3D-Modeled, 2D-Rendered Ships & Modules:** All spacecraft hulls, structural trusses, thrusters, RCS pods, weapons, ballast, and track hardware are modeled as hard-surface 3D objects in **Blender** using rounded, cylindrical, domed, and beveled geometry (never flat pancake boxes) so surface curvature catches directional light cleanly at every rotation.
  * **Per-Module Albedo + 3D Normal Map Pipeline (`tools/render_topdown.py`):** Each individual swappable/breakable module is rendered straight top-down through an orthographic camera into two aligned transparent PNGs — a clean flat **Albedo** texture (with subtle crevice AO, zero directional shadows baked in) and a **3D Normal Map** — keeping full modular garage swapping and tumbling zero-G breakapart debris 100% dynamic inside Godot 2D.
  * **Lighting Model (Unidirectional Sun + Track Lights + Ship-Local Glow):**
    * **Single Parallel Orbital Sun:** A harsh, unidirectional parallel Sun shining from a low side angle creates unmistakable high-contrast sunlit vs. vacuum-shadow sides across cylindrical hulls and tumbling debris as ships rotate 360°.
    * **Track-Side Local Lighting:** Illuminated track features (emitter buoys, gate beacons, industrial floodlights, hairpin warning kerbs) provide localized pools of light around the course so ships pick up dynamic colored bounce/highlights as they race past.
    * **Ship-Local Effects & Live Thermal Shader:** Real engine exhaust plumes cast localized glow onto rear engine cowlings, laser impacts flash on struck modules, and a shared blackbody thermal shader drives live per-module cherry-red → white-hot incandescence directly from each `ShipModule`'s `temp_c`.
  * **Production Timing:** Keep fast placeholder geometry active through the playable MVP milestones (Steps 3–6) so all final hull footprints, hardpoints, and part lists are locked before investing in full Blender art production.

### Track Technology Progression & Boundary Physics (Post-MVP Career Synergy)
* **League Tech Escalation:** As the player progresses through higher-paying circuits in a generational run and unlocks faster ship tiers, the race venues themselves upgrade in track technology — changing both **visual aesthetic** and **how the ship physically interacts with track edges**:
  * **Early Leagues — Industrial Orbital Frame (Vibe 2, Hard Physical Walls):**
    * *Visuals:* Prefabricated skeletal steel/titanium truss & containment-net highway suspended in orbit; translucent dark slate-blue mesh deck with faint transverse structural ribs, chunky metallic guardrails, industrial hazard stripes on tight hairpin outer walls, and alternating cyan/amber navigation strobes.
    * *Boundary Physics:* Solid, unforgiving physical rails — hitting the edge bounces/damages the drone and risks an outright crash (forcing deployment of a spare drone stock).
  * **Mid/High Leagues — Orbital Holo-Corridor (Vibe 1, Implemented Current Aesthetic):**
    * *Visuals:* Floating physical emitter buoys projecting a glowing translucent cyan-blue containment corridor in open space; edge-faded blue surface wash (clear down the middle so deep space shines through), subtle forward flow chevrons, dual-layer additive-glow energy rails, amber outer-wall warning kerbs on sharp hairpins, and a glowing Start/Finish gate.
    * *Boundary Physics (Future Mode):* Pure projected/AR course boundaries that the ship can **fly straight over** without crashing — instead incurring a **track-limits time penalty** while ordered **checkpoints** prevent corner-cutting/cheating. *(Currently solid collision remains enabled via `solid_walls` for MVP testing; switching to pass-through + time-penalty mode slots cleanly alongside the upcoming Checkpoint system.)*

### Career Roguelite Architecture — The Sol Circuit (3-Act Structure)
* **Core Premise & In-Universe Run Timer (Planetary Alignment):**
  * **The Sol Circuit** is a system-wide championship held only during a **±7° alignment of the three inner planets and the Sun**, occurring on average **once every ~40 years**.
  * Every run begins **12 years prior to alignment** as the solar system's qualifying hype ramps up—eliminating ludonarrative dissonance by giving each pilot a natural, finite career window instead of endless multi-decade careers.
  * **Pilot Selection:** At run start, the player chooses a pilot with randomized traits, strengths, weaknesses, and a reasonable starting age (generally up to **~58**, retiring by **~70**).
  * **Rare "Second Shot" Legacy Occurrence:** While pilots normally get only **one shot per lifetime**, on rare occasions a pilot who started their first Sol Circuit run very young (**ages 12–16**) can reappear ~40 years later (**around age 52–58**) as a separate second run—serving as a rare continuity event / Easter egg across runs.
* **Three-Act Pacing & Turn-Based Risk/Reward Loop:**
  * **Target Run Length:** **40 to 80 minutes** (⅔ to 1⅓ hours), with the average winning run peaking right around **60 minutes**.
  * **3 Acts (~4 years each):** Framed around ~16 quarterly events per Act (~48 turns total; exact turn counts and pacing details to be tuned in playtesting).
  * **Between-Event Decisions:** Each turn, the pilot spends limited time on risk/reward actions—entering races, negotiating or fulfilling sponsor deals, working at the shop for cash, investing in tech/R&D, or repairing/rebuilding—trying to maximize funds, reputation, and drone upgrades before the Act deadline.
  * **Act Failure:** Failing to meet an Act's qualifying bar means missing the Sol Circuit alignment window, ending the run.
* **Act-by-Act Progression Arc:**
  * **Act 1 — Scrapyard / Open Qualifiers:**
    * Starts in **cobbled-together, barely affordable mishmash drones** rather than purpose-built racers.
    * **Zero Backup Stocks:** Crashing once knocks the pilot out of the race and forces them to spend precious turn time/money rebuilding.
    * **Shady Bailouts:** Risky/shady backers can offer an emergency way back from a crash or setback in exchange for a cut of future winnings or future power.
    * **Goal:** Place well enough to build fame and attract a sponsor—*or* grind enough cash to self-sponsor—into Act 2.
    * **Weapons:** Available in Act 1 only at **steep cost and low efficiency** (e.g., expensive improvised **weld-on mounts** bolted onto scrapyard/utility hulls, restricted to **fixed dumbfire** with no targeting computer, heavy mass/off-axis CoM penalties requiring Ballast, and lower structural G-limits) — discouraging early guns naturally through physics & economics rather than an artificial ban.
  * **Act 2 — Minor / Qualifying Leagues:**
    * Unlocks **mid-tier, purpose-built racing technology** and **actual backup drone stocks**.
    * Manage reputation to earn/retain sponsors, upgrade hardware, and qualify for the Major Leagues.
    * **Weapons** enter the build economy as a genuine **money vs. mass** trade-off.
  * **Act 3 — Major / Solar Leagues:**
    * High-tier technology and full stocks; build system-wide prominence to earn entry into the Sol Circuit.
  * **Final Boss — The Sol Circuit:**
    * Acts as a *Slay the Spire*-style final boss after clearing all 3 Acts.
    * **Multi-Race Points Championship** (e.g., 3 races total); accumulating the highest total points across the series wins the Sol Circuit and completes the run.
* **Core Live Racing Architecture — Full Collision AI, "Consistently Inconsistent" Pilots & Tiered Aiming:**
  * **Full Collision AI:** Live, physical AI opponents racing and colliding on track alongside the player (not limited to asynchronous ghost/time-trial heats), running on the exact same honest Newtonian physics and part math as the player.
  * **"Consistently Inconsistent" AI Driving:** AI pilots must exhibit genuine **decision variance and realistic human-like mistakes** (e.g., initiating a flip-and-burn slightly too late and scraping or crashing into a wall, over-cooking a hairpin entry, varying apex lines)—never robotic perfection—so packs feel alive and believable.
  * **Tiered Aiming & Targeting Computer Parity:**
    * **Manual Hardpoint Aiming (Right Stick / No Targeting Computer):** Without a targeting computer, aiming in zero-G is inherently difficult; AI firing manually without a targeting computer must be **similarly inaccurate** to a human player aiming manually with the right stick.
    * **Targeting Computers (Higher-Tech / Expensive Upgrades):** As players and AI invest in higher-tier Targeting Computers, lead prediction and tracking accuracy improve substantially—and **AI equipped with a Targeting Computer uses the exact same targeting logic/accuracy tier as a human player's ship**.
  * **Weapons / Guns:** Real physical modules with both **monetary cost** and **mass/inertia penalties**—absent or exceedingly rare in Act 1, becoming strategic build choices in Acts 2–3 and the Sol Circuit.
* **Unlimited Backend Part Architecture (Hardpoint-Socketed Loadouts & True Asymmetric CoM / Ballast):**
  * **No Backend Part Cap:** Frontend slot limits are determined strictly by how many physical hardpoints a given hull carries, while the backend supports an **unlimited number of arbitrary attached parts** per ship (weapons, ballast, targeting computers, shields, radiators, chaff, extra tanks, etc.).
  * **Per-Ship Editor-Editable Hardpoints (`HardpointSocket extends Marker2D`):** Hardpoints are **not** hardcoded to the X-frame — every hull `.tscn` scene (X-frame, junkyard scrap-hauler, future chassis) defines its own hardpoints visually in the Godot 2D Editor via `Hardpoint*` `Marker2D` nodes (drag, rotate, add, or remove freely per ship). Each socket exposes Inspector properties (`firing_arc_deg` for `0°` fixed dumbfire vs. gimbal vs. `360°` turret, `is_weld_on` / `unlock_cost`, structural G-limit modifier, and allowed part categories) and automatically feeds exact position/rotation into live `_center_of_mass_m`, Parallel-Axis inertia, off-axis thrust torque (`r_engine × F_main`), and Ballast balancing.
  * **Unified Part Pipeline:** Any `ShipPart` can optionally provide a `visual_scene` (`ShipModule` + collider) so unlimited mounted parts automatically inherit exact position-based mass, Parallel-Axis inertia, individual thermal tracking (`external_heat_kw`), breakapart debris, and generic `ShipLoadout` serialization (replacing fixed 4-slot build assumptions).
* **Escalating Difficulty System (Heat / Ascension-Style):**
  * A *Hades* **Heat** / *Slay the Spire* **Ascension**-style escalating difficulty modifier system for advanced runs once players master the base career (specific modifiers to be designed in a later detail pass).
* **New MVP Definition & Incremental Build Roadmap (7 Steps):**
  * **MVP Target:** A complete, playable end-to-end **Sol Circuit Career Run** (3 randomized pilots → 3 Acts with live inner-planet alignment indicator, Act 1 0-stock clunkers + Shady Bailout, Act 2–3 backup stocks/sponsors/weapons → live 4–6 ship collision AI + 2 prototype weapons → 3-race Sol Circuit points finale → Win/Loss summary; configurable turns/Act starting at ~6–8 for rapid testing before tuning to the 40–80 min / 60 min avg curve).
  * **Step 0 — Unlimited Socketed Part Refactor & Shared Ship Base *(Completed)*:** Extracted `ship_base.gd` (shared physics/thermal/breakapart + `pilot_command` hook) beneath slim `player_ship.gd`; added `Hardpoint*` sockets across all 3 X-frame hulls (`2 / 4 / 6` sockets), unbounded `attached_parts` backend, `ModuleRole.HARDPOINT_MOUNT`, `BallastPart` + `ballast_module.tscn`, exact asymmetric CoM + off-axis main thruster torque (`r_engine × F_main`), and `GameState` attached-part PI integration.
  * **Step 1 — First Live Newtonian AI Racer *(Completed)*:** Added fast O(1) track projection/curvature helpers (`project_world_to_track`, `sample_centerline_at_arc`, `ship_checkpoint_crossed`) in `track.gd`, built `ai_ship.gd` (`extends ship_base.gd`) with live flip-and-burn stopping envelopes, delta-v steering, crippled-ship/wreck auto-respawn, and "consistently inconsistent" Pilot Profile variance (`skill`, `aggression`, `consistency`, `LATE_FLIP` / `WIDE_APEX` mistakes), plus an optional `AI Rival (Live Collision)` toggle in `main_menu.gd` / `race_manager.gd` / `minimap.gd`. *Verified across all 5 preset tracks, all 3 chassis sizes, T1→T3 scaling, and Rookie vs. Pro variance.*
  * **Step 2 — Multi-Ship Pack Racing, Collisions & Live Placement *(Completed)*:** Implemented staggered 2-column multi-ship starting grids (`1 / 3 / 5` AI rivals + `Spectate AI Race` mode with `LB/RB` camera cycling), pack overtaking/separation steering, live position HUD (`P1/6`) & top-left Race Standings panel, verified ship-to-ship physical collisions feeding into breakapart G-force physics, configurable per-race backup stock limits (`0` Act 1 sudden-death DNF vs. `1–3` stocks), and structured `race_finished` placement & championship points finish screens (`10 / 6 / 4 / 3 / 2 / 1`, `0` for DNF).
  * **Step 3 — Weapon Hardpoints, Ballast, Prototype Guns & 4-Tier Targeting Systems *(Completed)*:** Attached Inspector-editable `HardpointSocket` (`Marker2D`) scripts across all 3 X-frame hull scenes (`2 / 4 / 6` hardpoints); added `WeaponPart` (`12.7mm Autocannon` Fixed/Turret at `900 m/s`, `45 g` bullets, `500 × 65 g` live-shedding ammo, `1:1` tracers, exact Newtonian recoil & target impulse + per-module structural HP; higher-tier kinetic guns scale **Damage** and **Bullet Grouping Precision (`spread_deg`)**; and `85 kW Thermal Laser` Fixed/Turret with zero recoil/ammo/spread drawing `12 kW` waste heat into the shooter's shared Main HMS Heat Bus while dumping `85 kW` into struck enemy modules via `external_heat_kw`), **4-way Fixed Weapon Facing (`FWD / REAR / PORT / STBD`)**, `15 / 30 / 50 kg` Counter-Ballast, and **4-Tier Dedicated Avionics Targeting Systems (`TargetingComputerPart`, T1 ~35% / T2 ~75% / T3 ~95% / T4 ~100% + LOS-aware sub-module sniping)** owning **Tracking Accuracy (`wander_radius_m`)**, **Data Bus Precision (`bus_jitter_m`)**, and **Turret Swivel Speed (`turret_turn_rate_rad_s`)** (zero mount wobble) with Hold-`LT` default + optional Auto-Fire toggle and diegetic lock reticles; wired Build-a-Drone Custom Garage UI and a wall-free **Weapons Test Range** with static & moving target drones and live upright `TargetStatusOverlay` feedback (`OVERHEATING!`, pulsing `DRONE DISABLED` + charred hull tint).
  * **Step 4 — Career Backbone (`CareerState`), Save/Load & Minimal Turn Hub:** Persistent `career_save.json`, 3-pilot selector, inner-planet alignment display, and 4 turn actions (**Race**, **Work Shop**, **Garage / Repair / Buy**, **Sponsor Deal** + **Shady Bailout** recovery).
  * **Step 5 — Full 3-Act Progression, Sponsors & Qualification Gates:** Wire Act 1 (0-stock clunkers, unarmed, Fame-Sponsor or Cash self-fund exit) → Act 2 (backup stocks, mid-tier parts, sponsors, weapons) → Act 3 (full stocks, high-tier armed rivals) and Act deadline fail state.
  * **Step 6 — The Sol Circuit Finale (3-Race Points Championship):** 3-race championship across varied track archetypes, cumulative points standings, between-heat repair/loadout tweaks, and Victory/Defeat career summary (logging retired pilots for future legacy hooks).
  * **Step 7 — Pacing Tuning & Post-MVP Expansion:** Tune turns/economy to the 40–80 min (60 min avg) target; add Heat/Ascension escalating difficulty, expanded pilot traits, the rare **Second Shot (age 12–16 → ~58)** returning-pilot event, deeper sponsors, and expanded weapons/defenses/CMGs.
* **Part Manufacturers, Economy & Core Tech-Tier Progression Rule:**
  * Prize money, manufacturer catalogs with distinct design philosophies (e.g., ultra-light composite makers, high-`I_sp` nuclear/fusion engine houses, high-torque RCS specialists), roguelite shop drafts between races, and an in-game Garage UI respecting `SizeClass` compatibility.
  * Moving up in core tech tier (e.g., 1960s Chemical → Nuclear Thermal → MPD Plasma → Fusion Torch; Steel → Carbon-Composite; Hydrazine RCS → Plasma RCS) improves **acceleration, fuel staying time, AND turn rate together** (via lighter advanced materials + higher thrust density + higher `I_sp`), reserving heavy trade-off parts for specialized optional variants or weapons/defenses.
* **Intentionally Deferred to Tuning / Detail Passes:**
  * Exact turn count per Act, death-spiral economy tuning, specific pilot trait pools, sponsor contract terms, weapon stat sheets, and individual Heat/Ascension modifiers.
* **Advanced Propulsion & Attitude Control Parts:**
  * Full tech-tree progression across all 3 ship classes: 1960s Chemical (`310 s`) → Nuclear Thermal (`~900 s`) → Magnetoplasmadynamic / MPD Plasma (`~1,800 s`) → Fusion Torch / Epstein-style Drives (`2,500+ s`).
  * **Control Moment Gyroscopes — CMGs (Alternative Attitude Control to RCS):**
    * **Why CMGs instead of Simple Reaction Wheels:** Simple electric reaction wheels (accelerating a wheel up/down directly with a motor) are `~20×–50×` worse torque-to-weight than RCS (`~152 kW` peak power needed just to match a `730 N·m` Dart flip). **Scissored Control Moment Gyroscopes (CMGs)** pre-spin paired counter-rotating rotors to high RPM before the race and tilt their gimbals (`τ = ω_gimbal × H`) to multiply tiny actuator effort into racing-grade yaw torque.
    * **Analytical Simulation (Zero Physics-Engine Jank):** Never simulate high-RPM rotors with `RigidBody2D`/`PinJoint2D`; compute analytically in ~10 lines of GDScript (`H = I_rotor · Ω_rotor`, `τ = H · θ̇ · cos(θ)`) applied via `apply_torque()`.
    * **Material-Science Scaling Across Tech Tiers (`v_tip_max = √(σ / ρ)`):**
      * **T1–T2 (Steel / Titanium, `~350 m/s` rim speed, `~4,500 RPM`):** Authentic NASA Skylab/ISS-era tech. Fixed gimbal/bearing/battery mass (`~75–80 kg`) makes it clunky on a small Dart, but **exceptionally strong on a T1 Large Titan** — ditching the 4 huge external trusses (`112 kg` out at `r = 1.6–2.5 m`) slashes Titan inertia (`1,130 → ~740 kg·m²`) while matching RCS torque (`~4,330 N·m`), boosting T1 Titan turn rate from `3.7 → ~5.8 rad/s²` (`1.63 s` flip).
      * **T3–T4 (Carbon Nanotubes `~5,800 m/s` / Monocrystalline Graphene `~7,700 m/s`, `100,000–200,000+ RPM`):** Tiny paired `~2 kg` rings (`~5–8 kg` total system) match T4 Exotic RCS torque (`~1,675 N·m`) across **all** ship sizes (Small, Medium, Large) with a compact trussless core silhouette and minimal moment of inertia.
    * **Scaling Advantage on Heavy Ships:** Because `H ∝ m · r · v_tip ∝ L⁴` vs. RCS `τ ∝ L³` (against ship inertia `I ∝ L⁵`), CMG turn rate falls off as `1 / L` instead of RCS's `1 / L²` — making CMGs naturally stronger on bigger ships.
    * **Hard-Sci-Fi Tradeoffs & Balance (Prevents T4 CMG Titan from Being OP):**
      * **Zero Propellant Burn & Unlimited Clean Turns:** Because angular momentum is conserved in zero-G, accelerating into a turn and braking back to `0 rad/s` resets the gimbal to `0°` — clean flight never runs out of turns. Gimbal tilt only accumulates when absorbing **external torques** (wall scrapes / ship ramming).
      * **Zero Linear RCS (`L1`):** Pure rotation only — zero lateral/retro RCS micro-corrections; pilot relies 100% on flip-and-burn.
      * **Thermal Load:** Magnetic bearing drag (`~1–3 kW` idle) plus gimbal actuation losses (`~3–25 kW` during heavy flips depending on ship class) dump heat directly into the ship's **Heat Gauge**, cutting into Overburn thermal headroom. (Rotor spin-down over a 1-minute lap is negligible under healthy operation, `< 1%` RPM, unless bearing damage increases drag.)
      * **Extreme Crash Fragility & Zero Crumple Zones:** Unlike X-frame ships whose sacrificial outer trusses shear off to absorb wall clips, a trussless CMG craft sends every impact straight into the core and sub-millimeter magnetic bearings (`< 0.5 mm` gap). Even a moderate wall shock (`~12–20 G`) causes **rotor touchdown**: T1–T2 catcher bearings lock up (**GYRO SEIZURE** — heat spike, uncontrolled spin, lost steering), while T3–T4 ultra-high-RPM rotors (`17+ MJ` stored energy ≈ `4 kg` TNT) **shatter catastrophically** (instant wreck). Creates a clean **"No-Mistakes Glass-Cannon Time-Trialer" (CMG)** vs. **"Rugged Brawler" (X-Frame RCS)** split.
  * Weight-shedding hulls/tanks.
* **Weapons, Countermeasures & Combat Triangle (All Built on `ShipPart` Weight Math):**
  * Unmanned RC drone fleets (e.g., 4 drone stocks per race with respawn penalties), with hull hardpoint limits (`weapon_slots` / `defense_slots` on `HullPart`) giving Large hulls the firepower advantage.
  * **Weapons (`WeaponPart extends ShipPart`, plus higher-tech tiers of each):**
    * **Kinetic Repeaters:** Rapid projectile weapons; carry ammo mass (shedding weight as fired) and impart real Newtonian recoil impulses.
    * **Lasers:** Hitscan/beam energy weapons; no ammo mass, but generate heavy thermal load requiring heat dissipation.
    * **Missiles:** Guided ordnance; heavy payload mass that drops off the ship on launch.
  * **Countermeasures & Defenses (`DefensePart extends ShipPart`, plus higher-tech tiers of each):**
    * **Kinetic Shielding:** Counters Kinetic Repeaters at the cost of shield generator mass.
    * **Heat Dissipation Systems (Radiators / Heat Sinks):** Counters enemy Lasers *and* manages heat from your own high-output lasers/drives at the cost of radiator mass.
    * **Chaff Pods:** Counters Missiles by breaking guidance locks; sheds minor mass as charges are deployed.
  * **Optional Strategy & Physics Depth:**
    * Mid-race Pit/Refuel lanes and per-part physical Center-of-Mass / pixel-based rotational inertia (`I = Σ m_i · r_i²`).
    * **Range-Matched Track Scaling:** Automatically compute a craft's burn time / total potential travel distance and scale procedural track length to match (e.g., ~1/3 of range for 3-lap races or full range for 1-lap sprints) so T1 chemical drives and T4 exotic drives both face balanced fuel pressure.
    * **Mid-Race Drone Respawn Hotkey:** Eject/discard a stranded or damaged drone and launch a fresh drone from your remaining race stock.
    * **Future KBM Support:** Optional Mouse Point-to-Aim steering mode (using the same physical RCS flight computer) deferred past the gamepad-first MVP.

### Finalized Remaining MVP Scope (Self-Contained Executable / AppImage)
* **Design Scope Decisions (Locked In):**
  * **Gamepad-First (`STICK_AIM`):** Manual RCS, KBM controls, and the Prograde Velocity Indicator are explicitly **excluded** from the MVP.
  * **1-Lap Time Trial (Start → Finish):** Single-lap sprints keep T1–T4 fuel ranges playable without range-scaling complexity.
  * **Zero Disk Writes (Session-Only Records):** Best times are held purely in memory for the current play session (clean standalone executable / AppImage with no system file writes required for MVP).
* **Step 1 — Ordered Checkpoints, 1-Lap Race Loop, Trials-Style Countdown & Quick Restart:**
  * Evenly spaced ordered `Area2D` checkpoints around the track loop (with subtle visual highlight on the next active gate in `track_holo_overlay.gd`), enforcing sequential completion so crossing the Start/Finish line backward cannot cheat.
  * **Trials-Style Race Starts:** Full **`3 — 2 — 1 — GO!`** countdown on initial race entry; snappy 1-second **`READY — GO!`** countdown on restart.
  * **Quick Restart Hotkey (`quick_restart`):** Bound to controller **Select / Back / Minus** (`JOY_BUTTON_BACK`, button index `4`) for instant Trials-style 1-second restarts.
  * **Race HUD & Finish Overlay:** Live timer + checkpoint progress (`CP X / N`), finishing on Start/Finish crossing to display final time, `NEW BEST!` badge, and **Restart** / **Main Menu** options.
* **Step 2 — Main Menu, Session `GameState` & Pause Menu (Gamepad-Navigable):**
  * **Session `GameState` Autoload:** Stores selected track, ship weight class, tech tier, and in-memory best times keyed by `(Track, Tech Tier)` — **shared across all 3 weight classes** (recording both the winning time and winning weight class!).
  * **Menu Flow:** `Main Menu` → `Press Start` → `Time Trial` → `Select Track` (**5 curated deterministic preset tracks** + **6th Random Gen option** with live minimap preview & re-roll) → `Select Weight Class` (`Small / Medium / Large`) → `Select Tech Tier` (`T1–T4`, displaying the session's Best Recorded Time & winning class for that Track + Tier) → `Race`.
  * **Pause Menu (`Start` button during race):** Pauses simulation cleanly with **Resume**, **Restart** (triggers 1-second `READY — GO!`), and **Main Menu**.

---

## 1. Vision & Core Design Pillars

### 1.1 Honest Newtonian Physics & Component Mass Math
Every gameplay trade-off in **SPAAAAAAAAAACE** emerges from real 2D Newtonian mechanics (`GodotPhysics2D` with `gravity = 0`, `linear_damp = 0`, `angular_damp = 0`) rather than arbitrary stat multipliers:

* **Linear Motion (`F = M(t) · a`):** Total ship mass `M(t)` is the sum of dry component masses plus remaining fuel mass:
  ```text
  M(t) = m_hull + m_thruster + m_rcs + m_modules + m_fuel(t)
  ```
* **Rotational Motion (`τ = I(t) · α`):** Rotational moment of inertia `I(t)` scales with mass *and the square of each component's radial distance (`r²`) from the center of mass*:
  ```text
  I(t) = Σ (m_i · r_i²) + m_fuel(t) · r_tank²
  ```
* **Dynamic Fuel Depletion:** Thrusters consume fuel mass proportional to applied force (`fuel_burn_rate = Force × SpecificConsumption`). As fuel burns across a 3-lap race, both `M(t)` and `I(t)` decrease each physics frame, making the craft progressively lighter, faster to accelerate, and sharper to rotate on later laps.

### 1.2 Solving the "Small vs. Large Ship" Dilemma
Why wouldn't the smallest ship always win?

1. **Pure Racing Physics (Super-Linear Engine Scaling vs. `r²` Inertia Scaling):**
   * **Main Engines scale super-linearly:** Larger rocket engines achieve higher thrust density (`F_main / M`). A **Heavy Cruiser** has the highest straight-line acceleration and the strongest "flip-and-burn" retro-braking power when pointed directly opposite its velocity vector.
   * **Rotational Inertia scales with `r²`:** Because `I ∝ M · r²`, a large ship's rotational inertia grows much faster than its RCS torque. It rotates slowly (`α = τ_rcs / I`) and has weak lateral RCS relative to its mass.
   * **Resulting Driving Styles:**
     * **Light Ship ("Dart"):** Modest top acceleration, but snaps 180° almost instantaneously and has strong lateral RCS to arrest sideways drift. Excels on tight, technical hairpin tracks and is forgiving of late braking.
     * **Heavy Ship ("Cruiser"):** Blistering straight-line acceleration, but demands early commitment—pilots must initiate their 180° flip-and-burn well before a corner. Excels on sweeping high-speed circuits; punishes mistakes heavily.
2. **Future Roguelite & Drone Combat Loop (Post-MVP Architecture):**
   * Ships are **unmanned RC racing drones**, and racers enter each event with a **stock of ~4 drones** (respawning on destruction at a time/position penalty).
   * Heavy hulls can mount offensive weapons (missiles, lasers) with minimal percentage impact on their already-high inertia, hunting lighter drones.
   * Light drones must choose between running "naked" (maximum agility) or adding defensive modules (Shields, Chaff), which add mass and inertia, forcing larger thrusters and RCS packs in a classic roguelite build-crafting loop.

---

## 2. Architecture Overview

```text
[Main Menu (main_menu.tscn)]
   │  (Selected Ship, Track Seed, Control Mode)
   ▼
[GameState Autoload (game_state.gd)] ◄──► [user://best_times.cfg]
   │
   ▼
[Race Level (level.tscn)]
   ├── Track (track.gd): Procedural Curve2D Loop + Translucent Polygon2D + 12 Checkpoints
   ├── BackgroundController (background_generator.gd): 4 Parallax2D Layers (Stations & Asteroids)
   ├── PlayerShip (player_ship.gd): Newtonian RigidBody2D + Dynamic Fuel Mass + 3 Steering Modes
   └── HUD (hud.gd): Laps (1-3), Split/Best Timers, Fuel/Mass Readout, Prograde Velocity Vector
```

---

## 3. Proposed Changes by Component

### Component 1: Input Map & Multi-Mode Flight Controls

We will support both **Gamepad** and **Keyboard + Mouse (KBM)** out of the box, and allow switching between **three steering philosophies**:

1. **`STICK_AIM` (Gamepad Point-to-Aim):** Left stick direction sets target world heading (`stick.angle() + PI * 0.5`). The ship's fly-by-wire controller calculates the angular stopping distance from current `angular_velocity`, `rcs_torque`, and dynamic `inertia`, applying torque and counter-torque to land smoothly on the target angle.
2. **`MOUSE_AIM` (KBM Point-to-Aim):** Target world heading points from `PlayerShip.global_position` toward `get_global_mouse_position()`. Uses the exact same physical RCS torque and stopping-angle math as `STICK_AIM`—never snapping or cheating physics.
3. **`MANUAL_RCS` (Direct Rotational Thrust):**
   * Holding `turn_ccw` (Left Stick Left / `A` / `Left Arrow`) fires counter-clockwise RCS torque (`-rcs_torque`).
   * Holding `turn_cw` (Left Stick Right / `D` / `Right Arrow`) fires clockwise RCS torque (`+rcs_torque`).
   * When steering input is neutral (`abs(turn_axis) <= deadzone`), RCS automatically fires opposing torque to halt rotation—**unless** the ship is in **Decoupled Mode** (`toggle_rotational_stabilization` toggled off, or `hold_decoupled` held down), in which case the ship spins freely with zero angular damping.

#### [MODIFY] `project.godot`
Add KBM and manual RCS input actions alongside the existing joypad bindings:

| Action | Gamepad Binding | Keyboard / Mouse Binding | Purpose |
| :--- | :--- | :--- | :--- |
| `boost` | Right Trigger (Axis 5) | `W`, `Up Arrow`, `Left Mouse` | Main forward thruster |
| `stabilize_momentum` | L1 / LB (Button 9) | `S`, `Down Arrow`, `Space`, `Right Mouse` | Smart retro-burn / linear RCS brake |
| `turn_ccw` | Left Stick Left (Axis 0, -1.0) | `A`, `Left Arrow` | Manual RCS rotate counter-clockwise |
| `turn_cw` | Left Stick Right (Axis 0, +1.0) | `D`, `Right Arrow` | Manual RCS rotate clockwise |
| `look_left` / `right` / `up` / `down` | Left Stick (Axes 0 & 1) | — | Stick Point-to-Aim vector |
| `toggle_rotational_stabilization` | R1 / RB (Button 10) | `R` | Toggle Decoupled rotation mode |
| `hold_decoupled` | L2 / Left Trigger (Axis 4) | `Shift` | Momentary hold for Decoupled rotation |
| `cycle_steering_mode` | `Select` / `Back` (Button 4) | `Tab` | Cycle `STICK_AIM` / `MOUSE_AIM` / `MANUAL_RCS` |
| `quick_restart` | `Start` (Button 6) | `Backspace` | Restart current 3-lap race |
| `pause_menu` | `B` / East Button | `Escape` | Return to Main Menu |

---

### Component 2: Component Mass Math, Dynamic Fuel & 3 Ship Profiles

#### [NEW] `ship_defs.gd`
A static data/math script (`class_name ShipDefs`) that defines the 3 playable drones from physical component weights and computes derived telemetry for both `PlayerShip` and the Main Menu UI:

```text
Dry Mass:   M_dry = m_hull + m_engine + m_rcs
Wet Mass:   M_wet = M_dry + m_fuel_max
Inertia:    I(m_fuel) = I_dry + m_fuel * r_tank²   (where I_dry = 0.5 * M_dry * r_eff²)
```

| Stat / Component | 1. "Dart" (Light Drone) | 2. "Vector" (Medium Drone) | 3. "Titan" (Heavy Cruiser) |
| :--- | :--- | :--- | :--- |
| **Sprite (`SpaceShipsPack-AntuZ`)** | `A-01.png` (scale `0.28`) | `D-10.png` (scale `0.35`) | `H-16.png` (scale `0.45`) |
| **Hull + Frame Mass (`m_hull`)** | `0.45 kg` | `0.80 kg` | `1.50 kg` |
| **Main Engine Mass (`m_engine`)** | `0.20 kg` | `0.40 kg` | `1.00 kg` |
| **RCS Pack Mass (`m_rcs`)** | `0.15 kg` | `0.20 kg` | `0.30 kg` |
| **Dry Mass (`M_dry`)** | **`0.80 kg`** | **`1.40 kg`** | **`2.80 kg`** |
| **Max Fuel Mass (`m_fuel_max`)** | **`0.20 kg`** | **`0.40 kg`** | **`0.90 kg`** |
| **Wet Mass at Start (`M_wet`)** | **`1.00 kg`** | **`1.80 kg`** | **`3.70 kg`** |
| **Effective Radius (`r_eff`)** | `4.8` → `I_wet ≈ 11.5` | `6.0` → `I_wet ≈ 32.4` | `8.5` → `I_wet ≈ 133.6` |
| **Main Thrust (`F_boost`)** | `620 N` | `1,350 N` | `3,300 N` |
| **Linear Accel (Wet → Dry)** | `620 → 775 px/s²` | `750 → 964 px/s²` | **`892 → 1,178 px/s²`** *(Fastest)* |
| **RCS Torque (`τ_rcs`)** | `3,200 N·px` | `5,400 N·px` | `9,500 N·px` |
| **Angular Accel `α` (Wet → Dry)** | **`278 → 347 rad/s²`** *(Snappiest)* | `166 → 214 rad/s²` | `71 → 94 rad/s²` *(Slowest turn)* |
| **Lateral RCS Brake (`F_rcs_linear`)** | `240 N` (`240 px/s²` wet) | `320 N` (`178 px/s²` wet) | `420 N` (`113 px/s²` wet) |
| **Fuel Burn Rate (Main / RCS)** | `0.0022` / `0.0006 kg/s` | `0.0045` / `0.0010 kg/s` | `0.0105` / `0.0018 kg/s` |

> **Why these numbers work:**
> * **Titan (Heavy)** has **44% higher straight-line acceleration** than the Dart (`892` vs `620 px/s²` wet, climbing to `1,178 px/s²` as its `0.90 kg` fuel load burns off!), making it a monster on long straights and high-speed sweepers if you flip-and-burn early.
> * **Dart (Light)** has **nearly 4× higher angular acceleration** (`278` vs `71 rad/s²`) and **more than 2× stronger lateral RCS deceleration** (`240` vs `113 px/s²`), allowing it to snap 180° instantly and arrest sideways drift in tight hairpins.
> * If fuel reaches `0.0 kg`, main thrust drops to an emergency reserve mode (`25%` thrust) so the player isn't soft-locked, heavily rewarding fuel management over the 3 laps.

#### [MODIFY] `player_ship.gd`
* Apply selected ship profile on `_ready()` and recompute `mass` and `inertia` every `_physics_process(delta)` as `fuel_mass` decreases from main thruster and RCS usage.
* Implement the 3 steering modes (`STICK_AIM`, `MOUSE_AIM`, `MANUAL_RCS`) and decoupled rotation check (`not rotational_stabilize or Input.is_action_pressed("hold_decoupled")`).
* Dynamically control `$ExhaustSprite` visibility and scale based on active main thruster output (whether boosting manually or firing main engine during retro-braking).

---

### Component 3: Procedural Track Generation, Translucent Surface & Checkpoints

#### [MODIFY] `track.gd`
Replace the static 2-line setup with a procedural closed-loop spline track generator that supports both **Preset Track Archetypes** (seeded) and **Random Seeds**:

1. **Preset Track Profiles & Random Generation:**
   * **Track 1 — "Titan's Ring" (High-Speed Circuit):** Large radius (`~9,000 px`), wide lane (`520 px`), fewer radial control points (`10` points), low radial jitter. Long straights and sweeping curves where Heavy ships shine.
   * **Track 2 — "Lagrange GP" (Balanced Circuit):** Medium radius (`~7,500 px`), medium width (`440 px`), `14` control points with moderate chicane variation.
   * **Track 3 — "Kessler Slalom" (Technical Hairpins):** Tighter radius (`~6,500 px`), narrower lane (`380 px`), `18` control points with high radial oscillation creating sharp hairpins where Light ships dominate.
   * **Track 4 — "Random Sector" (Procedural Seed):** Generates a new random seed every time (with a "Re-roll Seed" button in the menu).
2. **Closed Spline Math (`Curve2D`):**
   * Generate `N` control points in polar coordinates `(R_i, θ_i)` around the origin with smooth Catmull-Rom tangents (`in` and `out` handles on a `Curve2D`), baked at even intervals (`bake_interval = 120.0`).
   * At each sampled centerline point `P_k` with unit tangent `T_k` and unit normal `N_k`:
     * `P_outer[k] = P_k + N_k * (Width / 2)`
     * `P_inner[k] = P_k - N_k * (Width / 2)`
3. **Translucent Track Surface & Visual Markings:**
   * **Track Bed (`Polygon2D` / Triangle Strip):** Generated between `P_outer` and `P_inner` with a translucent deep-cyan/slate fill (`Color(0.08, 0.22, 0.35, 0.32)`) so the player clearly sees the drivable track surface while still seeing the parallax space background beneath it.
   * **Centerline Guide (`Line2D`):** Subtle low-opacity tinted line (`Color(0.4, 0.8, 1.0, 0.2)`) along the spline centerline.
   * **Outer & Inner Walls (`Line2D` + `RectangleShape2D` segments):** High-contrast glowing border lines (`Color(0.2, 0.85, 1.0, 0.9)`) with continuous segment collision shapes.
   * **Start/Finish Line & Checkpoints:**
     * Checkered/highlighted visual gate at `P_0`, where `PlayerShip` spawns aligned with `T_0`.
     * `12` evenly spaced `Area2D` checkpoints along the track loop. Passing checkpoints in order (`0 -> 1 -> ... -> 11 -> 0`) increments the lap counter and records split/lap times, preventing players from reversing over the start line to cheat a lap.
     * Next active checkpoint is subtly highlighted on the track so the direction of travel is unmistakable.

---

### Component 4: Auto-Populated Multi-Layer Parallax Background

#### [NEW] `background_generator.gd`
Attached to a `BackgroundController` node in `level.tscn` (replacing the 5 hardcoded single-sprite `Parallax2D` nodes):
* Automatically reads the generated track's bounding box (with padding) and uses a seeded `RandomNumberGenerator` to populate **4 `Parallax2D` depth layers**:
  1. **Deep Space Stations (`scroll_scale = 0.04`, `z_index = -30`):** Large, distant stations from `kenney_space-shooter-extension/PNG/Sprites X2/Station/` (`spaceStation_017.png`–`025.png`), dimly modulated (`Color(0.5, 0.55, 0.7, 0.7)`).
  2. **Distant Asteroid Belt (`scroll_scale = 0.15`, `z_index = -25`):** Small/medium meteors from `kenney_simple-space/PNG/Default/meteor_*.png` and `kenney_space-shooter-extension/PNG/Sprites X2/Meteors/`.
  3. **Mid-Field Satellites & Debris (`scroll_scale = 0.30`, `z_index = -20`):** Satellites and structural parts scattered at medium scale.
  4. **Near-Field Asteroids (`scroll_scale = 0.55`, `z_index = -15`):** Closer, higher-contrast asteroids that streak past rapidly under the translucent track ribbon, providing immediate visual feedback for the ship's velocity vector and drift angle.

---

### Component 5: Pre-Race Menu, In-Race HUD & Persistent Best Times

#### [NEW] `game_state.gd`
An Autoload singleton (`GameState`) that:
* Holds current selections: `selected_ship_id` (`0..2`), `selected_track_id` (`0..3`), `custom_track_seed`, and `steering_mode` (`STICK_AIM`, `MOUSE_AIM`, `MANUAL_RCS`).
* Loads and saves best times per track (`best_race_time` for 3 laps and `best_lap_time` for a single lap, plus which ship set the record) using Godot's `ConfigFile` at `user://best_times.cfg`.

#### [NEW] `main_menu.tscn` & `main_menu.gd`
Set as the project's `run/main_scene` (or accessible at startup and via `Esc` from `level.tscn`):
* **Track Selector Panel:** Choose between *Titan's Ring (High-Speed)*, *Lagrange GP (Balanced)*, *Kessler Slalom (Technical)*, or *Random Sector* (with a Track Minimap Preview rendered via a `Line2D` thumbnail and saved **Best 3-Lap Time** / **Best Single Lap** display).
* **Ship Selector Panel:** Choose between *Dart (Light)*, *Vector (Medium)*, and *Titan (Heavy)*. Shows the ship's sprite, description, component mass breakdown (`Dry Mass`, `Fuel Mass`, `Moment of Inertia`), and normalized comparison bars for:
  * **Linear Acceleration (`F / M`)**
  * **Rotational Agility (`τ / I`)**
  * **Lateral RCS Control**
  * **Fuel Endurance**
* **Controls Selector:** Choose default steering mode (*Gamepad Stick Aim*, *Mouse Point-to-Aim*, or *Manual RCS Turn*) + quick control binding legend.
* **"Launch Race" Button:** Transitions into `level.tscn`.

#### [NEW] `hud.gd` (inside `level.tscn`)
A `CanvasLayer` HUD displaying:
* **Top-Left (Timing & Laps):**
  * `LAP 1 / 3` & `CHECKPOINT 4 / 12`
  * Current Lap Time, Last Lap Time, Total Race Time
  * Track Record (Best 3-Lap Race & Best Single Lap)
* **Bottom-Left (Ship Telemetry & Dynamic Mass):**
  * Speed (`px/s`)
  * Fuel Bar (`%` and remaining `kg`)
  * Live Ship Mass (`kg`) & Inertia (`I`) readout so you can watch the ship get lighter in real time as fuel burns
  * Steering Mode (`STICK AIM` / `MOUSE AIM` / `MANUAL RCS`) & Stabilizer Status (`COUPLED` vs `DECOUPLED`)
* **Center / Ship-Relative HUD:**
  * Subtle **Velocity Vector Indicator (Prograde Marker)** around the ship showing the exact direction the ship is drifting vs. where its nose is pointed—essential for Newtonian flight.
* **Race Finish Overlay:**
  * Appears upon completing Lap 3, showing Total 3-Lap Time, Best Lap Time, `NEW RECORD!` badges if applicable, and buttons for **Race Again (`Start` / `Backspace`)** or **Main Menu (`Esc`)**.

---

## 4. Verification Plan

1. **Headless / Script Validation:**
   * Run Godot CLI check (`godot --headless --quit --path /home/williamg/Projects/godot/spaaaaaaaaaace`) to verify all GDScript files, scenes, and UIDs parse with zero errors or warnings.
2. **Physics & Fuel Math Verification:**
   * Verify that selecting each of the 3 ships initializes the expected `mass` and `inertia`, that thrusting reduces `fuel_mass` and updates `RigidBody2D.mass` and `RigidBody2D.inertia` smoothly each physics frame, and that the Heavy ship accelerates faster in a straight line while the Light ship rotates ~4× faster.
3. **Controls Verification:**
   * Test all 3 steering modes (`STICK_AIM`, `MOUSE_AIM`, `MANUAL_RCS`) and verify that `Decoupled` mode (toggle `R`/`R1` or hold `Shift`/`L2`) disables automatic rotational braking.
4. **Track, Checkpoints & Persistence Verification:**
   * Verify closed-loop generation for all 3 preset tracks and random seeds, confirm translucent track surface rendering and wall collisions, complete a 3-lap run, and verify `user://best_times.cfg` persists records across restarts.
