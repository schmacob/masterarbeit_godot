import time

class TickHandler:
    def __init__(self, interval_seconds=1.0):
        self.interval_seconds = interval_seconds
        self.last_tick_time = time.time()

    def should_tick(self):
        return (time.time() - self.last_tick_time) >= self.interval_seconds
    
    def get_time_until_next_tick(self):
        elapsed = time.time() - self.last_tick_time
        return max(0.1, self.interval_seconds - elapsed)

    def tick(self):
        self.last_tick_time = time.time()