#!/usr/bin/env python3
import json
import secrets
import socket
import sys
from pathlib import Path


def main():
    directory, text = sys.argv[1:]
    try:
        endpoint = json.loads((Path(directory) / "receipt-endpoint.json").read_text())
        port = endpoint["port"]
        token = endpoint["token"]
        if not isinstance(port, int) or not 1 <= port <= 65535 or not isinstance(token, str):
            raise ValueError("invalid endpoint")
    except (OSError, ValueError, KeyError, TypeError):
        print("UNSUPPORTED: Pi の受領経路がありません。入力していません。", file=sys.stderr)
        return 6
    reply_id = "reply-" + secrets.token_hex(16)
    request = json.dumps({"id": reply_id, "token": token, "text": text}, ensure_ascii=False).encode() + b"\n"
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=3) as connection:
            connection.settimeout(12)
            connection.sendall(request)
            response = b""
            while b"\n" not in response and len(response) < 65536:
                chunk = connection.recv(4096)
                if not chunk:
                    break
                response += chunk
        result = json.loads(response.split(b"\n", 1)[0])
        if result.get("id") != reply_id:
            raise ValueError("receipt id mismatch")
        status = result.get("status")
        if status == "received":
            print(f"received {reply_id}")
            return 0
        if status in ("draft", "unknown-editor", "busy"):
            print(f"NOT_SENT: {status} ({reply_id})", file=sys.stderr)
            return 4 if status in ("draft", "unknown-editor") else 3
    except (OSError, ValueError, TypeError, AttributeError):
        pass
    print(f"UNKNOWN: 受理を確認できません ({reply_id})。再送しないでください。", file=sys.stderr)
    return 5


if __name__ == "__main__":
    sys.exit(main())
