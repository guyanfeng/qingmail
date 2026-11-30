"""Loopback POP3S fixture with predictable maildrops and a redacted wire transcript."""

from base64 import b64decode
from email.message import EmailMessage
from email.policy import SMTP
from itertools import count
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys


def message(subject, body, attachment=None):
    mail = EmailMessage(policy=SMTP)
    mail["From"] = "Fixture Sender <sender@example.test>"
    mail["To"] = "reader@example.test"
    mail["Subject"] = subject
    mail["Date"] = "Thu, 26 Nov 2026 10:00:00 +0000"
    mail.set_content(body, charset="utf-8", cte="8bit")
    if attachment is not None:
        mail.add_attachment(
            attachment, maintype="application", subtype="octet-stream", filename="sample.bin"
        )
    return mail.as_bytes()


def send_lines(connection, lines):
    stuffed = (b"." + line if line.startswith(b".") else line for line in lines)
    connection.sendall(b"+OK\r\n" + b"".join(line + b"\r\n" for line in stuffed) + b".\r\n")


def serve(connection, entries, session, mode, password, transcript, oauth_payload):
    connection.sendall(b"+OK test POP3S ready\r\n")
    authenticated = False
    with connection.makefile("rb") as reader:
        for line in reader:
            request = line.decode("utf-8").rstrip("\r\n")
            verb, _, argument = request.partition(" ")
            verb = verb.upper()
            verb_log = verb if verb in ("USER", "PASS", "AUTH") else request
            if verb == "AUTH" and argument.upper() == "XOAUTH2":
                verb_log = "AUTH XOAUTH2"
            print(f"{session} {verb_log}", file=transcript, flush=True)

            if verb == "QUIT":
                connection.sendall(b"+OK end of session\r\n")
                return
            if verb == "CAPA" and oauth_payload is not None:
                send_lines(connection, (b"SASL XOAUTH2",))
            elif verb == "AUTH" and oauth_payload is not None:
                if argument.upper() != "XOAUTH2":
                    connection.sendall(b"-ERR expected AUTH XOAUTH2 without an initial response\r\n")
                    continue
                connection.sendall(b"+ \r\n")
                response = reader.readline()
                if not response:
                    return
                print(f"{session} <redacted>", file=transcript, flush=True)
                try:
                    authenticated = b64decode(response.rstrip(b"\r\n"), validate=True) == oauth_payload
                except ValueError:
                    authenticated = False
                if authenticated:
                    connection.sendall(b"+OK maildrop ready\r\n")
                else:
                    # Echo only to the client to verify that its error redacts the synthetic response.
                    connection.sendall(b"-ERR invalid OAuth credentials " + response.rstrip(b"\r\n") + b"\r\n")
            elif verb == "USER" and argument == "reader@example.test":
                connection.sendall(b"+OK user accepted\r\n")
            elif verb == "PASS":
                if mode == "reject-auth":
                    connection.sendall(f"-ERR credentials rejected for {password}\r\n".encode())
                elif argument == password:
                    authenticated = True
                    connection.sendall(b"+OK maildrop ready\r\n")
                else:
                    connection.sendall(b"-ERR credentials rejected\r\n")
            elif not authenticated:
                connection.sendall(b"-ERR authenticate first\r\n")
            elif verb == "STAT":
                size = sum(len(raw) for _, raw in entries)
                connection.sendall(f"+OK {len(entries)} {size}\r\n".encode())
            elif verb == "UIDL" and mode != "no-uidl":
                send_lines(connection, (f"{number} {uid}".encode()
                                       for number, (uid, _) in enumerate(entries, start=1)))
            elif verb == "LIST" and not argument:
                send_lines(connection, (f"{number} {len(raw)}".encode()
                                       for number, (_, raw) in enumerate(entries, start=1)))
            elif verb in ("LIST", "TOP", "RETR") and not (verb == "TOP" and mode == "no-top"):
                parts = argument.split()
                expected_suffix = ["0"] if verb == "TOP" else []
                if not parts or parts[1:] != expected_suffix or not parts[0].isdigit():
                    connection.sendall(b"-ERR invalid command arguments\r\n")
                    continue
                number = int(parts[0])
                if not 1 <= number <= len(entries):
                    connection.sendall(b"-ERR no such message\r\n")
                    continue
                _, raw = entries[number - 1]
                if verb == "LIST":
                    connection.sendall(f"+OK {number} {len(raw)}\r\n".encode())
                elif verb == "TOP":
                    headers = raw.split(b"\r\n\r\n", 1)[0]
                    send_lines(connection, headers.split(b"\r\n") + [b""])
                else:
                    send_lines(connection, raw.removesuffix(b"\r\n").split(b"\r\n"))
            else:
                connection.sendall(b"-ERR unsupported command\r\n")


def main():
    run_directory = Path(sys.argv[1])
    mode = sys.argv[2]
    password = os.environ.get("QINGMAIL_POP3_FIXTURE_PASSWORD")
    oauth_token = os.environ.get("QINGMAIL_POP3_OAUTH_TOKEN")
    oauth_payload = (
        f"user=reader@example.test\x01auth=Bearer {oauth_token}\x01\x01".encode()
        if oauth_token else None
    )
    if password is None and oauth_payload is None:
        raise SystemExit("Set QINGMAIL_POP3_FIXTURE_PASSWORD or QINGMAIL_POP3_OAUTH_TOKEN")
    certificate = run_directory / "cert.pem"
    key = run_directory / "key.pem"
    subprocess.run(
        [
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", str(key), "-out", str(certificate), "-days", "1", "-subj", "/CN=localhost"
        ],
        check=True, timeout=10, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(certificate, key)

    entries = [
        ("other-uid", message("Other subject", "Other message")),
        ("target:uid-42", message("中文主题", "中文正文\n.\n.起始点\n..两个点", b"\x00\x7f\x80\xff")),
    ]
    if mode in ("bulk", "bulk-250", "delete-reorder"):
        message_count = 122 if mode == "bulk" else 250
        entries = [(f"bulk-{number}", message(f"Mail {number}", f"Body {number}"))
                   for number in range(1, message_count + 1)]
    elif mode == "duplicate-uidl":
        entries.append(entries[-1])

    if mode == "normal":
        subsequent_entries = entries[::-1]
    elif mode == "delete-reorder":
        removed = {"bulk-2", "bulk-121", "bulk-250"}
        subsequent_entries = [entry for entry in reversed(entries) if entry[0] not in removed]
    else:
        subsequent_entries = entries

    with socket.socket() as listener, (run_directory / "commands.log").open("w") as transcript:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        print(f"PORT {listener.getsockname()[1]}", flush=True)
        for session in count(1):
            client, _ = listener.accept()
            with client:
                client.settimeout(20)
                session_entries = entries if session == 1 else subsequent_entries
                try:
                    with context.wrap_socket(client, server_side=True) as connection:
                        serve(connection, session_entries, session, mode, password, transcript, oauth_payload)
                except (ssl.SSLError, ConnectionError, TimeoutError):
                    pass


if __name__ == "__main__":
    main()
