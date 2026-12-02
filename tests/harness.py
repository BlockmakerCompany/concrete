"""tests/harness.py - Shared harness for Concrete integration tests.

Launches bin/concrete_core as a short-lived foreground child, builds Wire
Protocol v2 frames, and inspects /dev/shm/concrete.data. The caller owns the
Engine lifecycle (context manager) so no orphaned processes are left behind.
"""
import os
import signal
import socket
import struct
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINE = os.path.join(ROOT, "bin", "concrete_core")
SHM_PATH = "/dev/shm/concrete.data"
SHM_SIZE = 4096
BLOCK_SIZE = 64
BLOCK_LAST = 63
FRAME_SIZE = 80
MAGIC = b"CONC"


def build_frame(block, seq=0, ttl=1, payload=b"", flags=0, magic=MAGIC):
    """Assemble an 80-byte Wire Protocol v2 frame.

    Layout: [magic:4][ttl:1][block_id:1][flags:2][seq_id:8 LE][payload:64]
    """
    if not 0 <= block <= 255 or len(payload) > BLOCK_SIZE:
        raise ValueError("invalid frame parameters")
    payload = payload + b"\x00" * (BLOCK_SIZE - len(payload))
    return magic + struct.pack("<BBHQ", ttl, block, flags, seq) + payload


def block_offset(block):
    return block * BLOCK_SIZE


def read_shm(block=None):
    with open(SHM_PATH, "rb") as f:
        data = f.read(SHM_SIZE)
    if block is None:
        return data
    off = block_offset(block)
    return data[off:off + BLOCK_SIZE]


def fresh_shm():
    try:
        os.unlink(SHM_PATH)
    except FileNotFoundError:
        pass


class Engine:
    """Context-managed concrete_core process. SIGTERM => exit code 0."""

    def __init__(self, port=8080, log="0", prefix=None):
        self.port = port
        self.log = log
        self.prefix = list(prefix) if prefix else []
        self.proc = None

    def __enter__(self):
        env = dict(os.environ, CONCRETE_PORT=str(self.port), CONCRETE_LOG=self.log)
        self.proc = subprocess.Popen(
            self.prefix + [ENGINE], env=env,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        time.sleep(0.3)  # let the engine bind ports and map SHM
        if self.proc.poll() is not None:
            raise RuntimeError("concrete_core exited during startup")
        return self

    def __exit__(self, *exc):
        # Under a strace prefix, SIGTERM must go to the engine itself
        self._signal_engine(signal.SIGTERM)
        if self.proc and self.proc.poll() is None:
            self.proc.wait(timeout=3)
            if self.proc.poll() is None:  # strace still alive: kill it
                self.proc.kill()
                self.proc.wait(timeout=3)
        # Last resort: make sure no engine survived under a tracer
        subprocess.run(["pkill", "-KILL", "-x", "concrete_core"],
                       capture_output=True)

    def _signal_engine(self, sig):
        subprocess.run(["pkill", "-TERM", "-x", "concrete_core"],
                       capture_output=True)

    @property
    def alive(self):
        return self.proc is not None and self.proc.poll() is None

    def send(self, frame, host="127.0.0.1", timeout=1.0):
        """Fire one UDP datagram at the ingestion port."""
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(timeout)
            s.sendto(frame, (host, self.port))


def wait_drain(seconds=0.15):
    """Give the engine's epoll loop time to settle before reading SHM."""
    time.sleep(seconds)
