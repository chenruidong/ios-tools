# Jiaobei

A pure-Swift iPhone & iPad Jiaobei (擲筊) moon-block divination app matching the web app's exact appearance, motion detection, and bundled bamboo/wood sound effects — with zero third-party dependencies.

## Features

- **Shake or tap to toss** — shake your iPhone/iPad (CoreMotion, enabled automatically with no permission prompt) or tap **擲筊 ↗** for a manual throw.
- **Always-on bamboo & wood sound effects** — plays the bundled bamboo rattle (`shake.m4a`) while shaking and the wood landing sound (`landing-quick.wav`) before revealing the answer.
- **Traditional outcomes** — two independent fair random bits: mixed faces → **聖筊**, both up → **笑筊**, both down → **怒筊**.
- **Clean, focused UI** — cream dotted backdrop, paper card with Mazu illustration and multiply-blended moon blocks, spinning block animation (stationary under Reduce Motion), result display, and manual toss button.

## Build & Test

From the repository root:

```bash
scripts/test.sh jiaobei
scripts/deploy.sh jiaobei
```

Regenerate the Xcode project after adding files:

```bash
python3 jiaobei/tools/make_project.py
```

## Launch Arguments (Visual Verification)

- `-DemoSheng` — deterministic **聖筊** state
- `-DemoXiao` — deterministic **笑筊** state
- `-DemoNu` — deterministic **怒筊** state
- `-DemoFlipping` — mid-toss spinning blocks state
