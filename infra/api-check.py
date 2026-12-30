"""Read-only API smoke test from the VPS or an external client."""
import json
import subprocess
import sys
import feeds


def check(domain, ip):
    api = "api." + domain
    editor = "editor." + domain
    args = ["curl", "--max-time", "12", "--noproxy", "*", "-sS", "--resolve", f"{api}:443:{ip}"]
    data = subprocess.check_output(args + ["-f", f"https://{api}/v1/catalog"])
    if json.loads(data)["schemaVersion"] != 1:
        raise ValueError("Unexpected catalog")
    feeds.check(domain, ip)
    for path, method, expected in [("/editor/login/", "GET", b"404"), ("/v1/catalog", "POST", b"405")]:
        result = subprocess.check_output(args + ["-o", "/dev/null", "-w", "%{http_code}",
                                                "-X", method, f"https://{api}{path}"])
        if result != expected:
            raise ValueError(f"{path}: {result!r}")
    refused = subprocess.run(["curl", "--max-time", "10", "--noproxy", "*", "-s",
                              "--resolve", f"{editor}:443:{ip}", "-o", "/dev/null",
                              f"https://{editor}/editor/login/"])
    if refused.returncode != 35:
        raise ValueError(f"Expected TLS rejection, got curl {refused.returncode}")
    print("PASS: catalog, feeds, ETag, editor denial, write denial")


if __name__ == "__main__":
    check(*sys.argv[1:])
