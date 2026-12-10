# Adaptive FPS Coach

**[▶ Play it in your browser](https://rohanwre.github.io/fps-coach/)** · **[Watch the AI demo](https://rohanwre.github.io/fps-coach/?demo)** · no install, works in desktop Chrome, Edge, and Firefox

An FPS duel against an AI opponent that adapts to your skill, with a coaching
agent that reads the fight and tells you how to improve, live during each round
and in a report after the match. Don't want to play? Click **Watch AI demo** and
a bot plays your side.

| Start menu | Live coaching during a round |
| --- | --- |
| ![Start menu](media/menu.jpg) | ![Live coaching callout during a round](media/live-coaching.jpg) |

![Post-match coaching report](media/report.jpg)

## What it does

- **Adaptive opponent.** Five difficulty levels (Beginner to Expert) that
  differ in reaction time, aim spread, fire rate, and movement. On Adaptive the
  enemy starts on Easy, drops a level after every round you lose (two if you
  never landed a hit), climbs only after two wins in a row, and eases off while
  you are one hit from death. It flanks around cover instead of waiting behind
  it, and its aim spread makes it play like a person, not an aimbot.
- **Training setup.** Pick a training type (Duel, Target practice where the
  enemy never shoots back, or a Tracking drill against a fast side-stepping
  target), an enemy type (Balanced, Rusher, Marksman, Strafer, Turret), and tune
  hits you can take, hits to down the enemy, enemy fire rate, accuracy, and
  speed, rounds, round time, and field of view. Choices are saved between visits.
- **Live tactical coaching.** Every couple of seconds the coach reads the
  macro state (both players' health, line of sight, distance to cover) and
  calls out when to take cover, retreat, or push.
- **Post-match coaching report.** Session stats are turned into weakness
  signals (accuracy, exposure, damage trades, losing rounds, early-round
  damage). Each one gets its own retrieval query against a tactics knowledge
  base, so every action item is grounded in a specific tip and says why it was
  chosen.
- **Research pipeline.** Every match writes a JSONL gameplay log (downloadable
  from the report screen). The Python side trains PPO agents through Godot RL
  Agents, benchmarks them against scripted baselines, and runs a fuller
  coaching analysis, including optional vision-language-model evidence from
  captured frames.

## How it's built

| Part | Tech |
| --- | --- |
| Game, AI opponent, in-game coach | Godot 4.6, GDScript, exported to WebAssembly |
| RL training | Python, Stable-Baselines3 PPO, Godot RL Agents |
| Offline coaching agent | Python: event windows, TF-IDF retrieval, optional OpenAI-compatible VLM |
| Tests | Python `unittest` (57 tests), headless Godot match smoke test |

### Performance in the browser

An earlier build froze for 100-250 ms about once a second during fights.
Profiling in Chrome (frame-time capture through the DevTools protocol, then
switching systems off one at a time) traced it to the shot effects: every shot
built a new tracer mesh and material, and on integrated graphics each one
stalled the driver. Shot effects are now pooled and their shaders are compiled
behind the start menu. Physics runs at a fixed 60 Hz with interpolation, so
movement stays smooth on 60-240 Hz screens. The mouse turns the camera
directly, and pointer lock asks for raw input. Result on an Intel iGPU laptop
at 180 Hz: no frames over 100 ms (previously 10-18 per 15 s) and a
99th-percentile frame time of 17 ms.

URL options: `?demo` starts the AI demo (add `&mode=targets|tracking`,
`&enemy=rusher|marksman|strafer|turret`, or `&difficulty=beginner` through
`expert` to pick what it plays), `?quality=low` drops shadows and fog for slow
machines, and `?quality=high` adds bloom.

The coaching logic exists twice on purpose: `coaching/agent_workflow.py` for
offline analysis, and `godot_project/scripts/CoachingAgent.gd`, a port of it
that runs in the browser where Python can't. Both use the same thresholds,
retrieval method, and knowledge base, and a test keeps the two copies of the
knowledge base identical.

## Repository Layout

- `godot_project/`: Godot 4 project, game scripts, scenes, and RL integration.
- `training/`: PPO training, policy playback, scripted baselines, benchmarks,
  and gameplay-log evaluation.
- `coaching/`: event-window building, VLM-compatible visual evidence parsing,
  retrieval-grounded coaching (post-session and per-moment), and coaching metrics.
- `coaching/knowledge/tips.md`: small local coaching knowledge base used by the
  retrieval workflow.
- `tests/`: standard-library unit tests for training and coaching scripts.

Generated training logs, trained models, screenshots, presentation artifacts,
and report artifacts are intentionally ignored by git.

## Requirements

- Python 3.12 recommended
- Godot 4.x with Mono support
- Local Godot RL Agents Python package available at `../godot_rl_agents`, or an
  equivalent editable install

Install Python dependencies from the repository root:

```bash
python -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
```

## Run Checks

Run the unit tests:

```bash
.venv/bin/python -m unittest discover tests
```

Compile the Python modules:

```bash
.venv/bin/python -m compileall coaching training tests
```

## Run The Godot Project

Open `godot_project/project.godot` in Godot 4.6 and press Play. You get the
start menu, matches, and coaching report. If a Python RL trainer is connected
(see below), the menu steps aside and the scene runs in training mode exactly as
before.

Run the headless end-to-end match test (plays two full matches with a bot and
checks the coaching report):

```bash
godot --headless --path godot_project --script res://tests/match_smoke_test.gd
```

### Build and publish the web version

The `Web` export preset in `godot_project/export_presets.cfg` builds without
thread support, so it runs on GitHub Pages without special server headers.
Install the Godot 4.6.3 export templates, then:

```bash
godot --headless --path godot_project --export-release "Web" ../builds/web/index.html
python -m http.server 8000 --directory builds/web   # try it at http://localhost:8000
```

The live site is the `gh-pages` branch: copy `builds/web/*` into it (keep the
`.nojekyll` file) and push.

For a headless smoke run, use your local Godot executable:

```bash
Godot --headless --path godot_project
```

On macOS, the executable may be inside a `.app` bundle, for example:

```bash
/path/to/Godot_mono.app/Contents/MacOS/Godot --headless --path godot_project
```

## Train A PPO Agent

Start Python first so Godot can connect to the RL sync server:

```bash
MPLCONFIGDIR=.mplconfig XDG_CACHE_HOME=.cache \
.venv/bin/python training/train_enemy.py \
  --timesteps 512 \
  --eval-episodes 1 \
  --experiment-name enemy_ppo_smoke \
  --save-model-path training/models/enemy_ppo_smoke.zip \
  --save-metadata-path training/models/metadata/enemy_ppo_smoke.json
```

Then run the Godot project. For longer experiments, increase `--timesteps` and
use the benchmark scripts in `training/`.

To train the player-side policy against a scripted enemy, add:

```bash
--agent-role player --scripted-enemy-profile hard
```

## Evaluate Gameplay Logs

Godot writes gameplay logs to its app user-data directory. Evaluate a log with:

```bash
.venv/bin/python training/evaluate_gameplay_logs.py \
  --input path/to/gameplay_log.jsonl \
  --output training/models/evaluation_metrics.json
```

Useful metrics include round completions, timeouts, shots fired, hits landed,
hit rate, damage dealt, damage taken, line-of-sight violations, and movement
jitter warnings.

## Run The Coaching Agent

### Post-session coaching report

Turn a whole gameplay log into a coaching report. This computes session stats
(hit rate, win rate, damage differential, survival time), scans event windows
for per-moment signals (missed shots, damage taken early in a round), and
grounds one action item per weakness in `coaching/knowledge/tips.md`:

```bash
.venv/bin/python coaching/run_session_coach.py \
  --input path/to/gameplay_log.jsonl \
  --output coaching/output/session_coaching.json
```

It prints a readable summary and writes the full JSON report. `--output`
defaults to `<log name>_coaching.json` next to the log; `--top-k` sets how many
knowledge-base passages are attached as grounding.

### Per-moment visual coaching

Build coaching windows from a gameplay log:

```bash
.venv/bin/python coaching/build_event_windows.py \
  --input path/to/gameplay_log.jsonl \
  --output coaching/output/windows.jsonl
```

Each window carries `round_time_sec` (seconds since the round started), which
the coach uses to detect early-round damage.

Run coaching with the offline visual-evidence fallback:

```bash
.venv/bin/python coaching/run_visual_coach.py \
  --input coaching/output/windows.jsonl \
  --output coaching/output/coaching.jsonl
```

To use a local OpenAI-compatible VLM instead of the offline fallback, set these
environment variables before running it:

- `COACH_VLM_ENDPOINT`: the server's base URL
- `COACH_VLM_MODEL`: the model name
- `COACH_VLM_API_KEY`: optional API key

## Windows

Use `.venv\Scripts\python` in place of `.venv/bin/python`, and activate the
virtual environment with `.venv\Scripts\activate`. Without Godot RL Agents
installed, the coaching scripts and the whole test suite still run on the
standard library alone.

## Notes For Review

This repository is intentionally kept focused on source code and runnable
configuration. Generated presentation decks, final-report assets, model
checkpoints, logs, and local screenshots are excluded so the codebase stays
small enough for inspection.
