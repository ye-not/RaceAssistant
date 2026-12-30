"""Read-only smoke checks for the same TLS endpoint used by infra/ra."""
import json
import subprocess
import sys


def fetch(host, ip, path, tag=None, port="443"):
    cmd = ["curl", "-sS", "--max-time", "10", "--noproxy", "*",
           "--connect-to", f"{host}:443:{ip}:{port}", "-w", "\n%{http_code}\n%header{etag}"]
    if tag:
        cmd.extend(["-H", "If-None-Match: " + tag])
    raw = subprocess.check_output([*cmd, f"https://{host}/{path}"])
    body, status, etag = raw.rsplit(b"\n", 2)
    if status != (b"304" if tag else b"200"):
        raise ValueError(f"{path}: HTTP {status.decode()}")
    if tag:
        if body or tag != etag.decode():
            raise ValueError("Invalid conditional response")
        return
    return json.loads(body), etag.decode()


def check(domain, ip, port="443"):
    host = "api." + domain
    for path, version, key in (("v1/links", 1, "links"), ("v1/updates", 1, "messages"),
                               ("v1/schedules", 1, "items"), ("v2/schedules", 2, "items")):
        feed, tag = fetch(host, ip, path, port=port)
        if feed["schemaVersion"] != version or not isinstance(feed[key], list):
            raise ValueError(f"Invalid {path}")
        if key == "links" and (feed["complete"] is not True or feed["count"] != len(feed[key])):
            raise ValueError("Incomplete links")
        if version == 2:
            if not tag:
                raise ValueError("Missing schedule ETag")
            fetch(host, ip, path, tag, port)


if __name__ == "__main__":
    check(*sys.argv[1:])
