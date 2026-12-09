import time
# import threading
import queue
import json

from src.MQTTClient import MQTTClient
from src.TickHandler import TickHandler
from src.SimCore import SimCore

def main():
    msg_queue = queue.Queue()  # thread-safe queue for MQTT messages
    mqtt_client = MQTTClient(msg_queue)
    sim_core = SimCore(mqtt_client)  # single simulation instance
    tick_handler = TickHandler(interval_seconds=60.0)

    while True:
        try:
            timout_time = tick_handler.get_time_until_next_tick()
            topic, payload = msg_queue.get(timeout=timout_time)  # blocks until timeout

            # seperate heartbeat, player position, and door/window messages
            topic_parts = topic.split("/")
            if len(topic_parts) >= 2 and topic_parts[0] == "game":
                message_type = topic_parts[1]

                try:
                    parsed = json.loads(payload)
                except json.JSONDecodeError:
                    continue  # e.g. the plain-text game/status; not for the simulator
                if message_type == "map":
                    map_name = parsed.get("payload", {}).get("map_name", "default")
                    sim_core.reload_sensors(map_name)
                else:
                    sim_core.handle_message(message_type, parsed)
        except queue.Empty:
            pass

        if tick_handler.should_tick():
            sim_core.tick()
            tick_handler.tick()


if __name__ == "__main__":
    main()