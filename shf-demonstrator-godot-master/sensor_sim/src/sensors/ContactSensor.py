

class ContactSensor:
    def __init__(self, device_id):
        self.device_id = device_id
        self.state = False  # default closed

    def update_state(self, state_open):
        self.state = state_open
        # if state_open == 1:
        #     self.state = "open"
        # else:
        #     self.state = "closed"
        print(f"ContactSensor {self.device_id} state updated to {self.state}")
        return self.state
    
    def get_state(self):
        return self.state