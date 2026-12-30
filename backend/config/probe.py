import http.client
import os

connection = http.client.HTTPConnection("127.0.0.1", 8000, timeout=3)
connection.request("GET", "/v1/catalog", headers={
    "Host": "api." + os.environ["RA_DOMAIN"], "X-Forwarded-Proto": "https",
})
if connection.getresponse().status != 200:
    raise SystemExit(1)
