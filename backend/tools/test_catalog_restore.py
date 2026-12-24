"""Run from backend/ with the project venv and PostgreSQL 16 binaries on PATH.

    python tools/test_catalog_restore.py -v

Uses only synthetic data. Each cluster gets an independent private socket.
This exercises a local logical transfer, not external backup storage or a
provider failover. The custom archive is kept outside both clusters only
for the duration of this test.
"""

import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import contextmanager


BACKEND = Path(__file__).resolve().parents[1]
DATABASE = "ra_backend"
PORT = "55431"
PUBLIC = "11111111-1111-4111-8111-111111111111"
PRIVATE = "22222222-2222-4222-8222-222222222222"


def snapshot():
    """Called in a fresh Django process to avoid reusing connections across clusters."""
    from django.test import Client

    from catalog.models import Circuit

    client = Client()
    listing = client.get("/v1/catalog")
    detail = client.get(f"/v1/catalog/{PUBLIC}")
    hidden = client.get(f"/v1/catalog/{PRIVATE}")
    rows = Circuit.objects.order_by("id").values_list("id", "name", "is_public")
    print(json.dumps({
        "rows": [(str(pk), name, visible) for pk, name, visible in rows],
        "listing": [listing.status_code, listing.json()],
        "detail": [detail.status_code, detail.json()],
        "hidden": [hidden.status_code, hidden.json()],
    }))


@contextmanager
def empty_cluster():
    with tempfile.TemporaryDirectory(prefix="ra-") as directory:
        root = Path(directory).resolve()
        data = root / "pg"
        # Do not inherit credentials, Django settings or libpq routing variables.
        env = {
            "PATH": os.environ["PATH"],
            "LC_ALL": "C",
            "PYTHONUTF8": "1",
            "PGHOST": str(root),
            "PGPORT": PORT,
            "RA_DB_SOCKET": str(root),
            "RA_DB_PORT": PORT,
        }

        def run(*args, **kwargs):
            return subprocess.run(
                args, cwd=BACKEND, env=env, check=True, stdout=subprocess.PIPE, **kwargs
            ).stdout

        run(
            "initdb", "-D", data, "--auth-local=peer", "--auth-host=reject",
            "--encoding=UTF8", "--locale=C",
        )
        ctl = ("pg_ctl", "-D", data, "-w")
        options = f"-c listen_addresses='' -k {shlex.quote(str(root))} -p {PORT}"
        run(*ctl, "start", "-l", root / "server.log", "-o", options)
        try:
            run("createdb", DATABASE)
            query = ("psql", "-XAt", "-v", "ON_ERROR_STOP=1", "-d", DATABASE, "-c")
            info = run(*query, """
                SELECT current_database(), current_setting('data_directory'),
                       current_setting('listen_addresses'), inet_server_addr() IS NULL
            """)
            if info.decode().strip() != f"{DATABASE}|{data}||t":
                raise RuntimeError("Unexpected cluster, database or TCP listener")
            yield run, query
        finally:
            run(*ctl, "stop", "-m", "fast")


class CatalogRestoreTests(unittest.TestCase):
    def test_round_trip(self):
        manage = (sys.executable, "manage.py")
        probe = (
            *manage, "shell", "-v", "0", "-c",
            "from tools.test_catalog_restore import snapshot; snapshot()",
        )
        directory = self.enterContext(tempfile.TemporaryDirectory(prefix="ra-copy-"))
        archive = Path(directory) / "catalog.dump"
        identity = "SELECT system_identifier FROM pg_control_system()"
        tables = "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'"

        with empty_cluster() as (run, query):
            source_id = run(*query, identity)
            self.assertEqual(run(*query, tables).strip(), b"0")
            run(*manage, "migrate", "--noinput")
            run(*query, f"""
                INSERT INTO catalog_circuit (id, name, is_public) VALUES
                ('{PUBLIC}', 'Circuit A', true), ('{PRIVATE}', 'Circuit B', false)
            """)
            before = json.loads(run(*probe))
            self.assertEqual(
                before["rows"], [[PUBLIC, "Circuit A", True], [PRIVATE, "Circuit B", False]]
            )
            public = {"id": PUBLIC, "name": "Circuit A"}
            self.assertEqual(before["listing"], [200, {"schemaVersion": 1, "items": [public]}])
            self.assertEqual(before["detail"], [200, {"schemaVersion": 1, "item": public}])
            self.assertEqual(before["hidden"], [404, {"error": "not_found"}])
            started = time.monotonic()
            run("pg_dump", "--format=custom", "--no-acl", "--file", archive, DATABASE)
            dump_seconds = time.monotonic() - started
            digest = hashlib.sha256(archive.read_bytes()).hexdigest()

        # The source has stopped and its data directory has been discarded.
        with empty_cluster() as (run, query):
            self.assertNotEqual(run(*query, identity), source_id)
            self.assertEqual(run(*query, tables).strip(), b"0")
            restore = (
                "pg_restore", "--single-transaction", "--no-owner", "--no-acl",
                "--dbname", DATABASE,
            )
            truncated = archive.with_suffix(".partial")
            truncated.write_bytes(archive.read_bytes()[:archive.stat().st_size // 2])
            with self.assertRaises(subprocess.CalledProcessError):
                run(*restore, truncated, stderr=subprocess.PIPE)
            self.assertEqual(run(*query, tables).strip(), b"0")

            self.assertEqual(hashlib.sha256(archive.read_bytes()).hexdigest(), digest)
            started = time.monotonic()
            run(*restore, archive)
            restore_seconds = time.monotonic() - started
            run(*manage, "migrate", "--check")
            self.assertEqual(json.loads(run(*probe)), before)
            print(
                f"2 rows preserved, 1 public, 1 hidden. SHA-256 {digest}. "
                f"Dump {dump_seconds:.3f}s, restore {restore_seconds:.3f}s."
            )


if __name__ == "__main__":
    unittest.main()
