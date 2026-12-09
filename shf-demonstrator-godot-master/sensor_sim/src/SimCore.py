
import time
import json
from datetime import datetime, timezone

from src.sensors.MotionSensor import MotionSensor
from src.sensors.ContactSensor import ContactSensor

class SimCore:
    mqtt_client = None
    last_heartbeat_time = None
    HEARTBEAT_TIMEOUT_SECONDS = 30
    def __init__(self, mqtt_client, map_name="default"):
        self.mqtt_client = mqtt_client
        self.map_name = map_name
        self.motion_sensors = {}
        self.contact_sensors = {}
        self.player_positions = {}
        self._load_sensors(map_name)

    def _config_path(self, map_name):
        return f"/config/maps/{map_name}/sensors.json"

    def _load_sensors(self, map_name):
        path = self._config_path(map_name)
        try:
            with open(path, "r") as f:
                config = json.load(f)
                self.create_sensors_from_config(config)
                print(f"Loaded sensors for map '{map_name}'")
        except FileNotFoundError:
            print(f"Sensor config not found: {path}")
        except json.JSONDecodeError:
            print(f"Invalid JSON in sensor config: {path}")

    def reload_sensors(self, map_name):
        self.map_name = map_name
        self.motion_sensors = {}
        self.contact_sensors = {}
        self.player_positions = {}
        self._load_sensors(map_name)
        print(f"Reloaded sensors for map '{map_name}'")

    def create_sensors_from_config(self, config):
        # implement to match this format
        # {
#   "sensors": {
#     "motion": {
#       "1" : {
#         "label"  : "Bewegungsmelder Küche",
#         "color": "#FF5733",
#         "map_position": [0,0],
#         "detection_area_type": "circle",
#         "detection_area_params": {
#           "radius": 5
#         },
#         "heartbeat_interval_seconds": 10,
#         "detection_hold_seconds": 5
#       }
#     }
#   }
# }
        sensors = config.get("sensors", [])
        for sensor_type, sensor_dict in sensors.items():
            if sensor_type == "motion":
                for sensor_id, params in sensor_dict.items():
                    label = params.get("label", f"Motion Sensor {sensor_id}")
                    room = params.get("room", "unknown")
                    # color = params.get("color", "#FF5733") # only used in frontend
                    map_position = params.get("map_position", [0,0])
                    # detection_area_type = params.get("detection_area_type", "circle") # TODO: not used for now, only support circle, but later implement rectangle and cone shaped detection areas as well
                    detection_area_params = params.get("detection_area_params", {"radius": 5})
                    # heartbeat_interval_seconds = params.get("heartbeat_interval_seconds", 10) # TODO: not used for now, sends value every tick
                    detection_hold_seconds = params.get("detection_hold_seconds", 5)

                    self.motion_sensors[sensor_id] = MotionSensor(
                        id=sensor_id,
                        label=label,
                        room=room,
                        global_position_in_map=map_position,
                        detection_radius=detection_area_params.get("radius", 5),
                        detection_hold_seconds=detection_hold_seconds
                    )
            elif sensor_type == "contact":
                for sensor_id, params in sensor_dict.items():
                    #match according to this format
    #                 "contact": {
    #   "1" : {
    #     "label"  : "Türkontakt Haustür",
    #     "type": "door",
    #     "device_id": "front-door-01",
    #     "room": "outside",
    #     "color": "#33FF57",
    #     "map_position": [0,0],
    #     "heartbeat_interval_seconds": 10
    #   },
                    label = params.get("label", f"Contact Sensor {sensor_id}")
                    device_id = params.get("device_id", f"contact-{sensor_id}")
                    room = params.get("room", "unknown")
                    # color = params.get("color", "#33FF57") # only used in frontend
                    # map_position = params.get("map_position", [0,0]) # not used for contact sensors for now, but could be used in the future to determine which door/window the sensor is attached to and visualize it in the frontend

                    self.contact_sensors[sensor_id] = ContactSensor(device_id=device_id)
            else:
                print(f"Unknown sensor type in config: {sensor_type}")




    def is_heartbeat_timeout(self):
        if not self.last_heartbeat_time:
            return True
        now = time.time()
        last_time = time.mktime(time.strptime(self.last_heartbeat_time, "%Y-%m-%dT%H:%M:%SZ"))
        return (now - last_time) > self.HEARTBEAT_TIMEOUT_SECONDS

    def handle_message(self, message_type, payload):
        if message_type == "heartbeat":
            timestamp = payload.get("time")
            if timestamp:
                self.last_heartbeat_time = timestamp
                    
        elif message_type == "position":
            pos_payload = payload.get("payload", {})
            player_id = pos_payload.get("player_id", 1)
            x = pos_payload.get("x", 0)
            y = pos_payload.get("y", 0)
            self.player_positions[player_id] = (x, y)

        elif message_type in ["door", "window"]:
            data_payload = payload.get("payload", {})
            print(f"Door/Window update: {data_payload}")
            for sensor in self.contact_sensors.values():
                print(f"Checking contact sensor {sensor.device_id} against payload device_id {data_payload.get('device_id')}")
                if sensor.device_id == data_payload.get("device_id"):
                    print(f"Updating contact sensor {sensor.device_id} state based on payload value {data_payload.get("open")}")
                    # "open" is either true or false
                    state_open = data_payload.get("open", False)
                    sensor.update_state(state_open)
            # TODO: handle_door_window_update(payload)

        else:
            print(f"Unknown game message type: {message_type}")
    
    def tick(self):

        # sensor_data = {
        #     "payload": {
        #         "value": 20 + 10 * (0.5 - time.time() % 10)  # some fake temperature value that changes over time
        #     },
        #     "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        # }
        # topic = f"sensors/kitchen/temperature"
        # self.mqtt_client.publish(topic, json.dumps(sensor_data))
        # print(f"Published fake sensor data to topic {topic}: {sensor_data}")

        # Message format on sensors/<type>/<id>, in the style of the game's topics:
        #   {"time": "2026-11-25T10:15:02.120Z", "id": ..., "label": ..., "room": ..., "value": 0|1}
        # time first (UTC, milliseconds), flat, only the fields a sensor knows.
        for sensor in self.motion_sensors.values():
            print(f"Updating motion sensor {sensor.id} in room {sensor.room} with player positions {self.player_positions}")
            detected = sensor.update_motion(self.player_positions)
            self._publish("motion", sensor.id, {
                "label": sensor.label, "room": sensor.room, "value": 1 if detected else 0})

        for sensor_id, sensor in self.contact_sensors.items():
            self._publish("contact", sensor_id, {
                "label": sensor.device_id, "value": 1 if sensor.get_state() else 0})

    def _publish(self, sensor_type, sensor_id, fields):
        now = datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        message = {"time": now, "id": sensor_id, **fields}
        self.mqtt_client.publish(f"sensors/{sensor_type}/{sensor_id}", json.dumps(message))