#!/usr/bin/env python3
"""Stand-in for the Google OAuth, Chrome Web Store V2 and Edge Add-ons APIs.

Each request reads the scenario from the file SCENARIO_FILE names (so one
server serves every test) and is appended to REQUEST_LOG as one JSON line.
Prints the port it listens on, then serves until killed.
"""

import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

ITEM = "/publishers/pub/items/ext"
EDGE = "/v1/products/prod"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body=None, location=None):
        data = json.dumps(body or {}).encode()
        self.send_response(status)
        if location:
            self.send_header("Location", location)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def route(self):
        with open(os.environ["SCENARIO_FILE"]) as f:
            scenario = f.read().strip()
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        with open(os.environ["REQUEST_LOG"], "a") as f:
            entry = {
                "method": self.command,
                "path": self.path,
                "auth": self.headers.get("Authorization", ""),
                "content_type": self.headers.get("Content-Type", ""),
                "upload_protocol": self.headers.get("X-Goog-Upload-Protocol", ""),
                "upload_file_name": self.headers.get("X-Goog-Upload-File-Name", ""),
                "client_id": self.headers.get("X-ClientID", ""),
                "bytes": len(body),
                "body": body.decode(errors="replace")[:500],
            }
            f.write(json.dumps(entry) + "\n")

        request = (self.command, self.path)
        if request == ("POST", "/token"):
            if scenario == "token_fail":
                return self.reply(400, {"error": "invalid_grant"})
            if scenario == "token_missing":
                return self.reply(200, {"token_type": "Bearer"})
            return self.reply(200, {"access_token": "tok"})
        if request == ("POST", "/upload/v2" + ITEM + ":upload"):
            # Enforces Chrome's documented CRX upload protocol: a CRX must come with
            # X-Goog-Upload-Protocol: raw.
            if body.startswith(b"Cr24") and self.headers.get("X-Goog-Upload-Protocol") != "raw":
                return self.reply(400, {"error": "CRX sent without X-Goog-Upload-Protocol: raw"})
            state = {"upload_async": "IN_PROGRESS", "upload_fail": "FAILED"}
            return self.reply(200, {"uploadState": state.get(scenario, "SUCCEEDED"), "crxVersion": "1.2.3"})
        if request == ("GET", "/v2" + ITEM + ":fetchStatus"):
            return self.reply(200, {"lastAsyncUploadState": "SUCCEEDED"})
        if request == ("POST", "/v2" + ITEM + ":publish"):
            if scenario == "publish_rejected":
                return self.reply(200, {"state": "REJECTED"})
            if scenario == "publish_warnings":
                return self.reply(200, {"state": "PENDING_REVIEW", "warningInfo": {"warnings": [{"reason": "LISTING", "description": "listing is incomplete"}]}})
            if scenario == "publish_no_warnings":
                return self.reply(200, {"state": "PENDING_REVIEW", "warningInfo": {"warnings": []}})
            return self.reply(200, {"state": "PENDING_REVIEW"})
        if request == ("POST", EDGE + "/submissions/draft/package"):
            if scenario == "edge_http_error":
                return self.reply(400, {"errorCode": "InvalidPackage", "message": "manifest is broken"})
            return self.reply(202, location=EDGE + "/submissions/draft/package/operations/op1")
        if request == ("POST", EDGE + "/submissions"):
            return self.reply(202, location=EDGE + "/submissions/operations/op2")
        if self.command == "GET" and self.path.startswith(EDGE) and "/operations/" in self.path:
            if scenario == "edge_fail":
                return self.reply(200, {"status": "Failed", "errorCode": "BadPackage", "message": "bad package", "errors": []})
            return self.reply(200, {"status": "Succeeded"})
        return self.reply(404, {"error": "no route for " + self.command + " " + self.path})

    do_GET = route
    do_POST = route


server = HTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
