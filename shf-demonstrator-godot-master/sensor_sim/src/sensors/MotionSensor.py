import time
# import json

class MotionSensor:
    id = None
    label = None
    room = None
    global_position_in_map = (0,0) # default position, x and y coordinate
    detection_radius = 5 # default detection radius in meters
    detection_hold_seconds = 1

    motion_detected = False
    motion_cooldown_end_time = 0
    prev_motion_state = False
    old_player_positions = {} # player_id -> (x, y)

    def __init__(self, id, label, room, global_position_in_map, detection_radius, detection_hold_seconds):
        self.id = id
        self.old_player_positions = {}
        self.motion_detected = False
        self.motion_cooldown_end_time = 0
        self.label = label
        self.room = room
        self.global_position_in_map = global_position_in_map
        self.detection_radius = detection_radius
        self.detection_hold_seconds = detection_hold_seconds

        self.motion_detected = False

    def update_motion(self, new_player_positions):
        real_detection = False
        for player_id, position in new_player_positions.items():
            is_moving = position != self.old_player_positions.get(player_id)
            if self.is_within_detection_radius(position) and is_moving:
                real_detection = True
            self.old_player_positions[player_id] = position

        if real_detection:
            # real movement seen — push the cooldown window forward
            self.motion_cooldown_end_time = time.time() + self.detection_hold_seconds

        # report True while inside the cooldown window, False once it expires
        self.motion_detected = time.time() < self.motion_cooldown_end_time
        return self.motion_detected
    
    def is_within_detection_radius(self, player_position):
        dx = player_position[0] - self.global_position_in_map[0]
        dy = player_position[1] - self.global_position_in_map[1]
        distance = (dx**2 + dy**2)**0.5
        return distance <= self.detection_radius