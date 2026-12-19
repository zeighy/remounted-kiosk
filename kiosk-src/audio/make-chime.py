# writes /usr/share/adw-audio/chime.wav: a short two-tone chime for the admin page's "Test sound" button
import math, os, struct, wave
RATE = 48000; os.makedirs("/usr/share/adw-audio", exist_ok=True)
out = [0.0] * int(RATE * 1.8)
for f, t0, d in ((880, 0.0, 1.0), (660, 0.5, 1.3)):
    for i in range(int(d * RATE)):
        t = i / RATE; env = min(1.0, t / 0.01) * math.exp(-4 * t / d)
        out[int(t0 * RATE) + i] += 0.45 * env * math.sin(2 * math.pi * f * t)
with wave.open("/usr/share/adw-audio/chime.wav", "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(RATE)
    w.writeframes(b"".join(struct.pack("<hh", int(v * 32767), int(v * 32767)) for v in out))
