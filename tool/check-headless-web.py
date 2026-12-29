"""Check the disposable local Linux container started by test-headless.sh."""

from hashlib import sha256
from http.client import HTTPSConnection
import json
import os
import ssl
import subprocess
import sys


project, expected = sys.argv[1], int(sys.argv[2])
cmd = ["docker", "compose", "--project-name", project, "exec", "-T", "manaserver", "/manaserver"]
output = subprocess.check_output(cmd + ["login"], text=True).splitlines()
code, fingerprint = [line.split()[-1] for line in output]
host = "127.0.0.1"
port = int(os.environ["MANA_WEB_PORT"])


def send(path, body=None, token=None, status=200):
    # The isolated host has a fresh self-signed identity. Pin it before sending
    # the code and token and keep both out of files, process args and logs.
    c = HTTPSConnection(host, port, context=ssl._create_unverified_context(), timeout=10)
    c.connect()
    if sha256(c.sock.getpeercert(True)).hexdigest() != fingerprint:
        raise ValueError("The console certificate changed")
    headers = {"X-ManaServer": "1", "Content-Type": "application/json",
               "Origin": f"https://{host}:{port}"}
    if token:
        headers["Authorization"] = "Bearer " + token
    c.request("POST" if body is not None else "GET", path,
              json.dumps(body) if body is not None else None, headers=headers)
    response = c.getresponse()
    assert response.status == status, (path, response.status)
    data = response.read()
    c.close()
    return json.loads(data) if body is not None else data


assert b"Mana Server" in send("/")
send("/api/status", {}, status=401)
token = send("/api/login", {"code": code})["token"]
send("/api/login", {"code": code}, status=401)
send("/api/ollama", {}, status=401)
assert send("/api/ollama", {}, token) == {"models": 0}
state = send("/api/status", {}, token)
assert state["public"] == state["private"] == expected and state["total"] == 2 * expected
subprocess.check_call(cmd + ["lock"])
send("/api/status", {}, token, status=401)
