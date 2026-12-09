# How to prepare the apartment in Sweet Home 3D

The apartment file `sweet_home_3d/home.sh3d` is the single source for the game, the sensors and
the Grafana floor plan. This guide lists what to enter in Sweet Home 3D, and in which format, so
the toolchain can read names, rooms and sensors from it.

> **Status (2026-11-26):** this format is agreed for step 5 of the plan
> (`0_docs/todos/2026-11-24_mqtt_native_plan.md`). Today the toolchain only reads the geometry
> (walls, rooms, door and window positions); names and sensors are read once step 5 is built.
> Entering them now already works and costs nothing.

## To do

- [ ] Give every room a name (section 2).
- [ ] Mark outdoor areas (garden, terrace) as outdoor (section 2).
- [ ] Give every door and window a unique name; mark the ones with a contact sensor (section 3).
- [ ] Add one hidden box per sensor, with its name in the sensor format (section 4).
- [ ] Save, export, prepare and build (section 5).

## 1. Rules that apply to everything

- **Ids come from Sweet Home 3D, not from names.** Every room, door, window and piece of
  furniture has a permanent internal id. The toolchain uses its first 8 characters
  (e.g. `04a1664e`) as the id in MQTT, the database and Grafana. Names are only labels.
- **Rename and move freely; never delete and re-create.** Renaming, moving, rotating and resizing
  keep the id, so the stored history stays attached. Deleting an item and drawing a new one,
  or copy and paste, creates a **new** id: the history of the old one no longer belongs to it.
- **One level only.** Multiple levels are not supported.
- **Units:** Sweet Home 3D's centimetres; the toolchain converts to metres.
- **Labels in German are fine.** Umlauts (ä, ö, ü, ß) are allowed everywhere.
- **The character `;` separates fields** in the name formats below. Do not use it inside a label.
  Spaces around `;` and `=` are ignored. Types and keys are not case-sensitive.

## 2. Rooms

Double-click a room in the plan (or Plan → Modify rooms):

| Field | Enter | Example |
|---|---|---|
| Name | The room's label, unique in the apartment. Shown on the Grafana floor plan and used to assign sensors to rooms | `Küche`, `Wohnzimmer`, `Flur`, `Bad` |
| Display ceiling | **On** for indoor rooms. **Off** marks an outdoor area: it is drawn as garden and is not part of the building that the game camera and the floor plan frame | Garden: off |

- Draw rooms so that they do not overlap: a sensor belongs to the room whose outline contains it.
- A room without a name is drawn but has no label, and sensors in it get no room.

## 3. Doors and windows

Double-click a door or window (or Furniture → Modify):

Name format: `<label>` or `<label>; contact`

| Part | Meaning | Example |
|---|---|---|
| `<label>` | Unique name of the door or window. Shown in Grafana (timelines, floor plan) | `Haustür`, `Terrassentür`, `Fenster Küche links` |
| `; contact` | Optional: this door or window has a contact sensor. Its readings appear as a contact sensor with the opening's id | `Haustür; contact` |

- Whether something is a door or a window is decided by its height above the floor: anything
  with an elevation above 1 cm is a window. Nothing to enter for that.
- The opening must swing in Sweet Home 3D (a model with a hinged sash) to open in the game.

## 4. Sensors

Each sensor is a **hidden box** at the sensor's position. Sweet Home 3D keeps hidden furniture in
the file, but leaves it out of the 3D view and the OBJ export, so it never appears in the game.

**Adding a sensor:**

1. Furniture catalog → Miscellaneous → **Box**, drop it where the sensor is mounted.
2. Double-click it (Furniture → Modify) and set:
   - **Name:** the sensor format below.
   - **X / Y:** the sensor's position (the box's centre is used).
   - **Elevation:** mounting height (e.g. `220` cm for a ceiling PIR).
   - **Angle:** the direction the sensor looks, for sensors with a field of view; the box's
     front side points that way.
   - **Width / depth / height:** anything small, e.g. 15 × 15 × 5 cm; the size is not used.
3. Untick **Visible** (in the Modify dialog, or in the furniture list's "Visible" column:
   Furniture → Display property → Visible).

Hidden boxes are not drawn in the plan either. To find or edit them, use the furniture list:
select the row and double-click it, or tick Visible for a moment.

**Name format:** `sensor: <type>; <label>; <key>=<value>; …`

| Part | Meaning |
|---|---|
| `sensor:` | Marks the box as a sensor. Boxes without it are ignored |
| `<type>` | One of the types below |
| `<label>` | The sensor's label, unique in the apartment. Shown in Grafana |
| `<key>=<value>` | Optional settings of the type; defaults apply when left out |

**Types and settings:**

| Type | Measures | Settings (default) |
|---|---|---|
| `motion` | Movement (PIR), 0 / 1 | `range` metres (4); `fov` field of view in degrees, 360 = all around, as on a ceiling (360); `hold` seconds the detection stays on (10) |
| `presence` | Presence also when standing still (mmWave), 0 / 1 | `range` (4); `fov` (120) |
| `temperature` | Room temperature in °C | – |
| `humidity` | Relative humidity in % | – |
| `co2` | CO₂ in ppm | – |
| `voc` | VOC index | – |
| `power` | Power of an appliance in W | `device` the appliance's name |

Every sensor may also carry `source=real` if it stands for a real device rather than a simulated
one (the default is `source=sim`); how a real device is linked will be added later.

**Examples:**

```
sensor: motion; Bewegungsmelder Küche; range=5; hold=10
sensor: motion; Bewegungsmelder Flur; range=3; fov=110
sensor: temperature; Temperatur Wohnzimmer
sensor: voc; Luftqualität Schlafzimmer
sensor: power; Smart Plug Wasserkocher; device=Wasserkocher
```

The room of a sensor is found automatically from its position (section 2); do not repeat it in
the name. Contact sensors on doors and windows are not boxes; see section 3.

## 5. After editing

1. Save `sweet_home_3d/home.sh3d`.
2. 3D view → **Export to OBJ format**, into `sweet_home_3d/`, with the same name as the `.sh3d`
   (`home.obj`); the export must sit next to the `.sh3d`, because the toolchain reads both.
3. `make prepare-obj` (writes the game's files, and from step 5 on the apartment's config).
4. `make build-native`, then restart the game.

## Quick reference

```
Room:            Name = <label>                                   Display ceiling off = outdoor
Door / window:   Name = <label>[; contact]
Sensor (box):    Name = sensor: <type>; <label>[; key=value]…     Visible off
```
