"""Send commands for the simulator's two generated fixture assets (no USB required)."""
import hashlib
import json
import struct
import sys
import time
from pathlib import Path
from uuid import UUID, uuid4

inbox = Path(sys.argv[1])
restore = Path(sys.argv[2])
asset = str(UUID(restore.joinpath("imported.receipt").read_text().strip().split("/")[0])).upper()
hidden = str(UUID(restore.with_name(restore.name + ".hidden").joinpath("imported.receipt").read_text().strip().split("/")[0])).upper()


def wait_for(read):
    end = time.monotonic() + 80
    while time.monotonic() < end:
        try:
            value = read()
            if value:
                return value
        except FileNotFoundError:
            pass
        time.sleep(0.25)
    raise RuntimeError("Timed out waiting for the simulator command receiver")


def send(action, assets, expected):
    def heartbeat():
        return json.loads((inbox / "receiver.json").read_text())
    before = wait_for(heartbeat)
    def fresh_heartbeat():
        current = heartbeat()
        return current if current != before else None
    beat = wait_for(fresh_heartbeat)
    job = str(uuid4()).upper()
    directory = inbox / beat["session"] / job
    directory.mkdir(parents=True)
    request = dict(version=1, id=job, session=beat["session"], tick=beat["tick"], action=action, assets=assets)
    tmp = directory / "request.partial"
    tmp.write_text(json.dumps(request))
    tmp.rename(directory / "request.json")

    def terminal():
        data = json.loads((directory / "receipt.json").read_text())
        return data if data["state"] != "processing" else None
    receipt = wait_for(terminal)
    for key in ("id", "session", "action", "assets"):
        assert request[key] == receipt[key], receipt
    assert receipt["state"] == expected, receipt
    return receipt["message"]


assert "1 of 2" in send("remove", [asset, str(uuid4()).upper()], "failed")
# The Hidden fixture can be returned only if Photos makes Hidden accessible.
# A nonexistent second asset makes this request fail atomically in either case.
hidden_result = send("remove", [hidden, str(uuid4()).upper()], "failed")
assert "0 of 2" in hidden_result or "1 of 2" in hidden_result, hidden_result
print("Hidden collection probe:", hidden_result, flush=True)
assert "confirmed removal of 1" in send("remove", [asset], "completed")
# Build two distinct, valid QuickTime fixtures with an extra top-level free atom.
# Import through the tested receiver to obtain actual PhotoKit identifiers.
preview_assets = []
for i in (1, 2):
    padding = bytes(i)
    data = Path("Tests/restore-fixture.mov").read_bytes() + struct.pack(">I4s", 8 + i, b"free") + padding
    directory = restore.parent / hashlib.sha256(data).hexdigest()
    directory.mkdir()
    temp = directory / "preview.partial"
    temp.write_bytes(data)
    temp.rename(directory / f"preview-{i}.mov")
    identifier = wait_for(lambda: (directory / "imported.receipt").read_text()).strip().split("/")[0]
    preview_assets.append(str(UUID(identifier)).upper())
print(send("show", preview_assets, "completed"))
