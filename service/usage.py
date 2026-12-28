"""How busy this computer is: processor, graphics card and memory, each as a percent.

Windows only for the graphics card (its performance counters, the ones Task Manager reads, so any make of card).
Nothing is measured unless somebody has asked in the last half minute.  Run by itself it prints five readings.
"""
import ctypes
import os
import re
import threading
import time

_LOCK = threading.Lock()
_NOW: dict = {}
_ASKED = 0.0
_THREAD: threading.Thread | None = None
PERIOD = 2.0


def read() -> dict:
    """The last reading: {"cpu": 12, "gpu": 80, "ram": 61}. A figure that cannot be measured is left out."""
    global _ASKED, _THREAD
    with _LOCK:
        _ASKED = time.time()
        if _THREAD is None or not _THREAD.is_alive():
            _THREAD = threading.Thread(target=_loop, daemon=True)
            _THREAD.start()
        return dict(_NOW)


def _loop() -> None:
    meter = None
    while True:
        if time.time() - _ASKED > 30:      # nobody is looking
            if meter:
                meter.close()
                meter = None
            with _LOCK:
                _NOW.clear()
            time.sleep(1)
            continue
        try:
            if meter is None or time.time() - meter.opened > 60:   # reopened so new programs on the card are counted
                if meter:
                    meter.close()
                meter = _Windows() if os.name == "nt" else _Linux()
                meter.sample()
                time.sleep(1)
            now = meter.sample()
            now = {k: max(0, min(100, round(v))) for k, v in now.items() if v is not None}
            with _LOCK:
                _NOW.clear()
                _NOW.update(now)
        except Exception:
            meter = None
        time.sleep(PERIOD)


class _Linux:
    def __init__(self):
        self.opened, self.last = time.time(), None

    def close(self) -> None:
        pass

    def sample(self) -> dict:
        out: dict = {}
        with open("/proc/stat") as f:
            n = [int(x) for x in f.readline().split()[1:]]
        idle, total = n[3] + n[4], sum(n)
        if self.last and total > self.last[1]:
            out["cpu"] = 100 * (1 - (idle - self.last[0]) / (total - self.last[1]))
        self.last = (idle, total)
        m = {}
        with open("/proc/meminfo") as f:
            for line in f:
                k, v = line.split(":")
                m[k] = int(v.split()[0])
        out["ram"] = 100 * (1 - m["MemAvailable"] / m["MemTotal"])
        return out


class _Value(ctypes.Structure):
    _fields_ = [("status", ctypes.c_ulong), ("number", ctypes.c_double)]


class _Item(ctypes.Structure):
    _fields_ = [("name", ctypes.c_wchar_p), ("value", _Value)]


class _Memory(ctypes.Structure):
    _fields_ = [("size", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [(n, ctypes.c_ulonglong) for n in "abcdefg"]


class _Windows:
    DOUBLE, MORE = 0x00000200, 0x800007D2

    def __init__(self):
        self.opened = time.time()
        self.pdh = p = ctypes.WinDLL("pdh")
        H = ctypes.c_void_p
        p.PdhOpenQueryW.argtypes = [ctypes.c_wchar_p, ctypes.c_void_p, ctypes.POINTER(H)]
        p.PdhAddEnglishCounterW.argtypes = [H, ctypes.c_wchar_p, ctypes.c_void_p, ctypes.POINTER(H)]
        p.PdhCollectQueryData.argtypes = [H]
        p.PdhCloseQuery.argtypes = [H]
        p.PdhGetFormattedCounterValue.argtypes = [H, ctypes.c_ulong, ctypes.c_void_p, ctypes.POINTER(_Value)]
        p.PdhGetFormattedCounterArrayW.argtypes = [H, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong),
                                                   ctypes.POINTER(ctypes.c_ulong), ctypes.c_void_p]
        for f in (p.PdhOpenQueryW, p.PdhAddEnglishCounterW, p.PdhCollectQueryData, p.PdhCloseQuery,
                  p.PdhGetFormattedCounterValue, p.PdhGetFormattedCounterArrayW):
            f.restype = ctypes.c_ulong
        self.query, self.cpu, self.gpu = H(), H(), H()
        if p.PdhOpenQueryW(None, None, ctypes.byref(self.query)):
            raise OSError("no performance counters")
        # "Utility" is the figure Task Manager shows; older Windows has only "Time".
        if p.PdhAddEnglishCounterW(self.query, r"\Processor Information(_Total)\% Processor Utility", None, ctypes.byref(self.cpu)):
            if p.PdhAddEnglishCounterW(self.query, r"\Processor(_Total)\% Processor Time", None, ctypes.byref(self.cpu)):
                self.cpu = None
        if p.PdhAddEnglishCounterW(self.query, r"\GPU Engine(*)\Utilization Percentage", None, ctypes.byref(self.gpu)):
            self.gpu = None

    def close(self) -> None:
        try:
            self.pdh.PdhCloseQuery(self.query)
        except Exception:
            pass

    def sample(self) -> dict:
        p, out = self.pdh, {}
        p.PdhCollectQueryData(self.query)
        if self.cpu:
            v = _Value()
            if not p.PdhGetFormattedCounterValue(self.cpu, self.DOUBLE, None, ctypes.byref(v)) and v.status in (0, 1):
                out["cpu"] = v.number
        if self.gpu:
            g = self._card()
            if g is not None:
                out["gpu"] = g
        m = _Memory()
        m.size = ctypes.sizeof(_Memory)
        if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m)):
            out["ram"] = float(m.load)
        return out

    def _card(self) -> float | None:
        """The busiest kind of work on the busiest card, as Task Manager shows it: every program's share of one
        engine kind (3D, Compute, Cuda...) on one card is added up, and the largest sum is the figure."""
        p, size, count = self.pdh, ctypes.c_ulong(0), ctypes.c_ulong(0)
        if p.PdhGetFormattedCounterArrayW(self.gpu, self.DOUBLE, ctypes.byref(size), ctypes.byref(count), None) != self.MORE:
            return None
        buf = ctypes.create_string_buffer(size.value)
        if p.PdhGetFormattedCounterArrayW(self.gpu, self.DOUBLE, ctypes.byref(size), ctypes.byref(count), buf):
            return None
        items = ctypes.cast(buf, ctypes.POINTER(_Item))
        sums: dict = {}
        for i in range(count.value):
            it = items[i]
            if it.value.status not in (0, 1) or not it.name:
                continue
            k = re.search(r"luid_(\w+?_\w+?)_phys_(\d+)_eng_(\d+)_engtype_(.+)$", it.name)
            key = (k.group(1), k.group(2), k.group(3), k.group(4)) if k else it.name
            sums[key] = sums.get(key, 0.0) + it.value.number
        return max(sums.values()) if sums else 0.0


if __name__ == "__main__":
    for _ in range(5):
        print(read(), flush=True)
        time.sleep(PERIOD + 0.2)
