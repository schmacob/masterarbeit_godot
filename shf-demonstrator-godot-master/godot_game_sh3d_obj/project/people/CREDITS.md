# Character models

The people walking around the floor plan: two men and one woman, rigged the same
way and carrying the same eleven animation clips — of which this project plays
two, `*_Idle` and `*_Walk` (see `scripts/Mannequin.gd`).

Every garment is a separate material with a flat colour and no texture, which is
what lets `scripts/Appearance.gd` dress each person differently at run time.

| File | Pack |
| --- | --- |
| `man_1.glb`, `man_2.glb` | [Animated Men Pack](https://poly.pizza/bundle/Animated-Men-Pack-DAC9SDgMQT) |
| `woman_1.glb` | [Animated Women Pack](https://poly.pizza/bundle/Animated-Women-Pack-HHSKxnk1mY) |

Made by [Quaternius](https://quaternius.com/), downloaded from
[Poly Pizza](https://poly.pizza/u/Quaternius) on 2026-09-29.

**Licence: CC0 1.0 (public domain).** No attribution is required; this file
records where they came from so they can be updated or replaced later. Both
packs hold more characters than are used here.

To add one: drop the `.glb` beside these and add its path to `Appearance.MODELS`.
Godot imports it on its own in the editor; headless, run
`godot --headless --path <project> --import`. Any rig works as long as its clip
names contain "idle" and "walk", and the materials it wants tinted are named
after what they cover (shirt, pants, hair, skin, …).
