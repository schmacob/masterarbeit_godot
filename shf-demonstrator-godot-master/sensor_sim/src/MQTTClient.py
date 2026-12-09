import paho.mqtt.client as mqtt
import threading
import queue

class MQTTClient:
    def __init__(self, msg_queue):
        self.msg_queue = msg_queue
        self.client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id="sensor_sim")
        self.client.on_connect = self.on_connect
        self.client.on_message = self.on_message
        self.client.connect("mqtt-broker", 1883, 60)
        threading.Thread(target=self.client.loop_forever, daemon=True).start() 

    def on_connect(self, client, userdata, _connect_flags, reason_code, _properties):
        print("MQTT connected:", reason_code)
        # topics to subscribe to
        self.client.subscribe([("game/#", 0), ("sensors/#", 0)])

    def on_message(self, client, userdata, msg):
        # print(f"Received message on {msg.topic}: {msg.payload}")
        # route message to other thread
        self.msg_queue.put((msg.topic, msg.payload.decode()))

    def publish(self, topic, payload):
        try:
            self.client.publish(topic, payload)
            # print(f"Published to {topic}: {payload}")
        except Exception as e:
            print(f"Failed to publish message: {e}")

    def is_connected(self):
        return self.client.is_connected()