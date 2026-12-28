"""Wake on LAN: this computer's own network card addresses, and the "magic packet" that wakes another computer.

Dec 28 2026, the owner: wake on LAN works on his laptop, so build it into the service. A phone on Tailscale cannot
reach a sleeping computer, but another computer in the same house can: it shouts the sleeper's card address on the
house network and the card wakes its computer. So each service says which card addresses are its own (the app
remembers them), and any service will send the packet for an address the app hands it.

Run by itself it prints this computer's card addresses.
"""
import os
import re
import socket
import subprocess
import threading
import time

MAC = re.compile(r"^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}$")
_LOCK = threading.Lock()
_OWN: list[str] = []
_READ = 0.0
_BUSY = False

# Tests only: ("127.0.0.1", port) sends the packets there, not onto the network.
TEST_TO: tuple[str, int] | None = None


def tidy(mac: str) -> str:
    """AA:BB:CC:DD:EE:FF, or "" when it is not a card address."""
    mac = str(mac).strip()
    if not MAC.match(mac):
        return ""
    mac = mac.replace("-", ":").upper()
    return "" if mac in ("00:00:00:00:00:00", "FF:FF:FF:FF:FF:FF") else mac


def _read() -> list[str]:
    found: list[str] = []
    try:
        if os.name == "nt":
            # Wired and Wi-Fi cards only, plugged in or not: a laptop wakes on whichever one it sleeps on.
            out = subprocess.run(
                ["powershell", "-NoProfile", "-NonInteractive", "-Command",
                 "Get-NetAdapter -Physical | Where-Object { $_.MediaType -match '802' } | "
                 "Sort-Object { $_.Status -ne 'Up' } | ForEach-Object { $_.MacAddress }"],
                capture_output=True, text=True, timeout=20, creationflags=0x08000000).stdout
            found = out.split()
        else:
            for name in sorted(os.listdir("/sys/class/net")):
                base = f"/sys/class/net/{name}"
                if os.path.exists(base + "/device"):      # a real card, not a tunnel or a bridge
                    with open(base + "/address", encoding="ascii") as f:
                        found.append(f.read())
    except (OSError, subprocess.SubprocessError):
        pass
    out: list[str] = []
    for m in found:
        m = tidy(m)
        if m and m not in out:
            out.append(m)
    return out[:6]


def _refresh() -> None:
    global _OWN, _READ, _BUSY
    try:
        got = _read()
        with _LOCK:
            if got:
                _OWN = got
            _READ = time.time()
    finally:
        _BUSY = False


def own() -> list[str]:
    """This computer's card addresses as last read. Never waits: the first answer after a start may be empty."""
    global _BUSY
    with _LOCK:
        stale = time.time() - _READ > 3600
        if stale and not _BUSY:
            _BUSY = True
            threading.Thread(target=_refresh, daemon=True).start()
        return list(_OWN)


def packet(mac: str) -> bytes:
    return b"\xff" * 6 + bytes.fromhex(tidy(mac).replace(":", "")) * 16


def _house_addresses() -> list[str]:
    """This computer's own addresses on house networks: not itself, not Tailscale, not an unconfigured card."""
    seen: list[str] = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            seen.append(info[4][0])
    except OSError:
        pass
    try:   # the card the internet goes out of, in case the name gave nothing useful
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))
            seen.append(s.getsockname()[0])
    except OSError:
        pass
    out: list[str] = []
    for a in seen:
        p = [int(x) for x in a.split(".")]
        if p[0] == 127 or (p[0] == 169 and p[1] == 254) or (p[0] == 100 and 64 <= p[1] <= 127):
            continue
        if a not in out:
            out.append(a)
    return out


def send(macs: list[str]) -> int:
    """The magic packet for each address, out of every house network card. Says how many cards it went out of."""
    packets = [packet(m) for m in macs]
    if TEST_TO:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            for p in packets:
                s.sendto(p, TEST_TO)
        return 1
    cards = 0
    for a in _house_addresses():
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                s.bind((a, 0))
                for _ in range(3):
                    for p in packets:
                        for port in (9, 7):
                            s.sendto(p, ("255.255.255.255", port))
                    time.sleep(0.05)
            cards += 1
        except OSError:
            continue
    return cards


if __name__ == "__main__":
    print("card addresses:", _read() or "none found")
    print("house addresses to send from:", len(_house_addresses()))
