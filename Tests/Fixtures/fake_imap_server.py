"""Loopback IMAP fixture with configurable read-only mailbox snapshots."""

import argparse
from base64 import b64decode
from contextlib import nullcontext
from dataclasses import dataclass
from itertools import count
from pathlib import Path
import re
import socket
import ssl
from time import sleep


@dataclass(frozen=True)
class Message:
    raw: bytes
    flags: str
    internal_date: str


def message(subject, sender, body, hour=10, flags="", encoding="7bit"):
    raw = (
        f"From: {sender}\r\n"
        "To: User <user@example.com>\r\n"
        f"Subject: {subject}\r\n"
        f"Date: Thu, 26 Nov 2026 {hour:02}:00:00 +0800\r\n"
        "Content-Type: text/html; charset=utf-8\r\n"
        f"Content-Transfer-Encoding: {encoding}\r\n"
        f"\r\n{body}\r\n"
    ).encode()
    return Message(raw, flags, f"26-Nov-2026 {hour:02}:30:00 +0800")


def bulk_message(uid):
    return message(f"Message {uid}", "Fixture <sender@example.test>", f"<p>Message {uid} body</p>")


def uid_number(value):
    number = int(value)
    if not 1 <= number <= 0xffffffff:
        raise ValueError("expected a nonzero 32-bit UID")
    return number


def uid_list(value):
    return tuple(uid_number(part) for part in value.split(","))


def matching_uids(uid_set, sequences):
    highest = max(sequences, default=0)
    ranges = []
    for item in uid_set.split(","):
        start, separator, end = item.partition(":")
        first = highest if start == "*" else uid_number(start)
        last = (highest if end == "*" else uid_number(end)) if separator else first
        ranges.append((min(first, last), max(first, last)))
    return [uid for uid in sequences if any(first <= uid <= last for first, last in ranges)]


def normalize_flag(flag):
    value = flag.strip().lstrip("\\").lower()
    known = {
        "seen": "\\Seen",
        "flagged": "\\Flagged",
        "answered": "\\Answered",
        "deleted": "\\Deleted",
        "draft": "\\Draft",
    }
    return known.get(value, "\\" + value.capitalize())


def header_data(raw, section):
    headers = raw.split(b"\r\n\r\n", 1)[0]
    if section == "HEADER":
        return headers + b"\r\n\r\n"
    fields = set(section.removeprefix("HEADER.FIELDS (").removesuffix(")").encode().split())
    return b"".join(
        line + b"\r\n" for line in headers.split(b"\r\n")
        if line.partition(b":")[0].upper() in fields
    ) + b"\r\n"


def send_fetch(sock, sequence, uid, mail, section, split):
    metadata = ""
    payload = mail.raw
    if section:
        payload = header_data(mail.raw, section)
        metadata = (
            f' FLAGS ({mail.flags}) INTERNALDATE "{mail.internal_date}"'
            f" RFC822.SIZE {len(mail.raw)}"
        )
    prefix = (
        f"* {sequence} FETCH (UID {uid}{metadata} BODY[{section}] {{{len(payload)}}}\r\n"
    ).encode()
    if split:
        # Leave the first command outstanding and deliver the literal in separate TLS records.
        sleep(0.5)
        sock.sendall(prefix)
        sleep(0.1)
        sock.sendall(payload + b")\r\n")
        sleep(0.1)
    else:
        sock.sendall(prefix + payload + b")\r\n")


def serve(
    sock,
    messages,
    uidvalidity,
    uidnext,
    session,
    transcript,
    split_body_responses,
    oauth_payload,
    sasl_ir,
    supports_move,
    supports_trash,
    trash_literal,
    select_read_only,
    select_uidvalidity,
):
    sequences = {uid: index for index, uid in enumerate(sorted(messages), start=1)}
    unseen = next((index for uid, index in sequences.items() if "\\Seen" not in messages[uid].flags), None)
    bodies_served = 0
    authenticated = False
    writable = False
    selected_mailbox = None
    trash = {}
    oauth_capabilities = ""
    if oauth_payload is not None:
        oauth_capabilities = " AUTH=XOAUTH2 SASL-IR" if sasl_ir else " AUTH=XOAUTH2"
    move_capability = " MOVE" if supports_move else ""
    sock.sendall(
        f"* OK [CAPABILITY IMAP4rev1{move_capability}{oauth_capabilities}] fake server ready\r\n".encode()
    )
    with sock.makefile("rb") as reader:
        for line in reader:
            text = line.decode("utf-8", "replace").rstrip("\r\n")
            tag, _, command = text.partition(" ")
            if not command:
                continue
            verb, _, arguments = command.partition(" ")
            verb = verb.upper()
            upper = command.upper()
            if transcript:
                logged = verb if verb in ("LOGIN", "AUTHENTICATE") else command
                print(f"{session} {logged}", file=transcript, flush=True)

            if verb == "LOGIN":
                if arguments in ('"user@example.com" "test-password"', 'user@example.com "test-password"'):
                    authenticated = True
                    sock.sendall(f"{tag} OK LOGIN completed\r\n".encode())
                else:
                    sock.sendall(f"{tag} NO [AUTHENTICATIONFAILED] invalid credentials\r\n".encode())
            elif verb == "AUTHENTICATE" and oauth_payload is not None:
                mechanism, _, response = arguments.partition(" ")
                if mechanism.upper() != "XOAUTH2" or (not sasl_ir and response):
                    sock.sendall(f"{tag} NO [AUTHENTICATIONFAILED] unexpected XOAUTH2 command\r\n".encode())
                    continue
                if not sasl_ir:
                    sock.sendall(b"+ \r\n")
                    continuation = reader.readline()
                    if not continuation:
                        return
                    response = continuation.decode("ascii", "replace").rstrip("\r\n")
                try:
                    valid = b64decode(response, validate=True) == oauth_payload
                except ValueError:
                    valid = False
                if valid:
                    authenticated = True
                    sock.sendall(f"{tag} OK AUTHENTICATE completed\r\n".encode())
                else:
                    # Echo only to the client to verify that its error redacts the synthetic response.
                    sock.sendall(f"{tag} NO [AUTHENTICATIONFAILED] invalid OAuth credentials {response}\r\n".encode())
            elif oauth_payload is not None and not authenticated and verb in ("EXAMINE", "UID"):
                sock.sendall(f"{tag} NO [AUTHENTICATIONFAILED] authenticate first\r\n".encode())
            elif verb == "EXAMINE":
                unseen_response = f"* OK [UNSEEN {unseen}] First unseen\r\n" if unseen else ""
                writable = False
                selected_mailbox = "INBOX"
                sock.sendall((
                    f"* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft)\r\n"
                    f"* {len(messages)} EXISTS\r\n* 0 RECENT\r\n"
                    f"{unseen_response}"
                    f"* OK [UIDVALIDITY {uidvalidity}] UIDs valid\r\n"
                    f"* OK [UIDNEXT {uidnext}] Predicted next UID\r\n"
                    "* OK [PERMANENTFLAGS ()] Read-only mailbox\r\n"
                    f"{tag} OK [READ-ONLY] EXAMINE completed\r\n"
                ).encode())
            elif verb == "SELECT":
                writable = not select_read_only
                selected_mailbox = "INBOX"
                selected_uidvalidity = select_uidvalidity or uidvalidity
                access = "READ-ONLY" if select_read_only else "READ-WRITE"
                permanent_flags = "" if select_read_only else "\\Seen \\Flagged \\Deleted"
                mailbox_kind = "Read-only" if select_read_only else "Writable"
                unseen_response = f"* OK [UNSEEN {unseen}] First unseen\r\n" if unseen else ""
                sock.sendall((
                    f"* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft)\r\n"
                    f"* {len(messages)} EXISTS\r\n* 0 RECENT\r\n"
                    f"{unseen_response}"
                    f"* OK [UIDVALIDITY {selected_uidvalidity}] UIDs valid\r\n"
                    f"* OK [UIDNEXT {uidnext}] Predicted next UID\r\n"
                    f"* OK [PERMANENTFLAGS ({permanent_flags})] {mailbox_kind} mailbox\r\n"
                    f"{tag} OK [{access}] SELECT completed\r\n"
                ).encode())
            elif verb == "CAPABILITY":
                sock.sendall((
                    f"* CAPABILITY IMAP4rev1 ID{move_capability}{oauth_capabilities}\r\n"
                    f"{tag} OK CAPABILITY completed\r\n"
                ).encode())
            elif verb == "LIST":
                mailboxes = [r'(\HasNoChildren) "/" "INBOX"']
                if supports_trash:
                    if trash_literal:
                        name = b"Trash"
                        sock.sendall(
                            f'* LIST (\\HasNoChildren \\Trash) "/" {{{len(name)}}}\r\n'.encode()
                            + name + b"\r\n"
                        )
                    else:
                        mailboxes.append(r'(\HasNoChildren \Trash) "/" "Trash"')
                sock.sendall(
                    "".join(f"* LIST {mailbox}\r\n" for mailbox in mailboxes).encode()
                )
                sock.sendall(f"{tag} OK LIST completed\r\n".encode())
            elif verb == "ID":
                sock.sendall(f'* ID ("name" "QingMail")\r\n{tag} OK ID completed\r\n'.encode())
            elif upper == "UID SEARCH ALL":
                result = "".join(f" {uid}" for uid in sequences)
                sock.sendall(f"* SEARCH{result}\r\n{tag} OK SEARCH completed\r\n".encode())
            elif upper.startswith("UID STORE "):
                match = re.match(
                    r"(?i)^UID STORE (\S+) ([+-])FLAGS(?:\.SILENT)?\s+\(([^)]*)\)$",
                    command,
                )
                if not writable or match is None:
                    sock.sendall(f"{tag} BAD invalid STORE command\r\n".encode())
                    continue
                try:
                    uids = matching_uids(match.group(1), sequences)
                except ValueError:
                    sock.sendall(f"{tag} BAD invalid UID set\r\n".encode())
                    continue
                for uid in uids:
                    current = set(messages[uid].flags.split()) if messages[uid].flags else set()
                    requested = {
                        normalize_flag(flag)
                        for flag in match.group(3).split()
                    }
                    if match.group(2) == "+":
                        current.update(requested)
                    else:
                        current.difference_update(requested)
                    messages[uid] = Message(
                        messages[uid].raw,
                        " ".join(sorted(current)),
                        messages[uid].internal_date,
                    )
                sock.sendall(f"{tag} OK STORE completed\r\n".encode())
            elif upper.startswith("UID MOVE "):
                if not writable or not supports_move or not supports_trash:
                    sock.sendall(f"{tag} NO MOVE unavailable\r\n".encode())
                    continue
                match = re.match(
                    r"(?i)^UID MOVE (\S+)\s+(?:\"((?:[^\"\\]|\\.)*)\"|(\S+))$",
                    command,
                )
                if match is None:
                    sock.sendall(f"{tag} BAD invalid MOVE command\r\n".encode())
                    continue
                target = (match.group(2) or match.group(3) or "").replace('\\"', '"')
                if target != "Trash":
                    sock.sendall(f"{tag} NO unknown mailbox\r\n".encode())
                    continue
                try:
                    uids = matching_uids(match.group(1), sequences)
                except ValueError:
                    sock.sendall(f"{tag} BAD invalid UID set\r\n".encode())
                    continue
                for uid in uids:
                    trash[uid] = messages.pop(uid)
                sequences = {
                    uid: index
                    for index, uid in enumerate(sorted(messages), start=1)
                }
                sock.sendall(f"{tag} OK MOVE completed\r\n".encode())
            elif upper.startswith("UID FETCH "):
                requested, _, attributes = upper.removeprefix("UID FETCH ").partition(" ")
                if "FLAGS" in attributes and "BODY" not in attributes:
                    try:
                        uids = matching_uids(requested, sequences)
                    except ValueError:
                        sock.sendall(f"{tag} BAD invalid UID set\r\n".encode())
                        continue
                    for uid in uids:
                        sock.sendall(
                            f"* {sequences[uid]} FETCH (UID {uid} FLAGS ({messages[uid].flags}))\r\n".encode()
                        )
                    sock.sendall(f"{tag} OK FETCH completed\r\n".encode())
                    continue
                header = re.search(r"BODY\.PEEK\[(HEADER(?:\.FIELDS \([^)]*\))?)\]", attributes)
                section = header[1] if header else ""
                if not header and "BODY.PEEK[]" not in attributes:
                    sock.sendall(f"{tag} BAD unsupported FETCH items\r\n".encode())
                    continue
                try:
                    uids = matching_uids(requested, sequences)
                except ValueError:
                    sock.sendall(f"{tag} BAD invalid UID set\r\n".encode())
                    continue
                split = split_body_responses and not section
                for uid in uids:
                    send_fetch(sock, sequences[uid], uid, messages[uid], section, split)
                sock.sendall(f"{tag} OK FETCH completed\r\n".encode())
                if split:
                    bodies_served += len(uids)
                    if bodies_served >= len(messages):
                        sock.sendall(b"* BYE test session completed\r\n")
                        return
            elif verb == "LOGOUT":
                sock.sendall(f"* BYE logging out\r\n{tag} OK LOGOUT completed\r\n".encode())
                return
            else:
                sock.sendall(f"{tag} BAD unsupported command\r\n".encode())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port", type=int)
    parser.add_argument("certfile")
    parser.add_argument("keyfile")
    parser.add_argument("--split-body-responses", action="store_true")
    parser.add_argument("--message-count", type=int, help="generate UIDs 1 through N")
    parser.add_argument("--uidvalidity", type=uid_number, default=777)
    parser.add_argument("--next-uidvalidity", type=uid_number, help="UIDVALIDITY after the first session")
    parser.add_argument("--remove-uids", type=uid_list, default=(), help="comma-separated UIDs to omit after reconnect")
    parser.add_argument("--add-uids", type=uid_list, default=(), help="comma-separated new UIDs after reconnect")
    parser.add_argument("--command-log", type=Path, help="write a redacted session-numbered transcript")
    parser.add_argument("--oauth-token", help="enable XOAUTH2 with a synthetic token for user@example.com")
    parser.add_argument("--no-sasl-ir", action="store_true", help="require a separate XOAUTH2 response line")
    parser.add_argument("--supports-move", action="store_true", help="advertise and implement UID MOVE")
    parser.add_argument("--no-trash", action="store_true", help="omit the special-use \\Trash mailbox")
    parser.add_argument("--trash-literal", action="store_true", help="return the Trash mailbox name as a literal")
    parser.add_argument("--select-read-only", action="store_true", help="return SELECT as READ-ONLY")
    parser.add_argument("--select-uidvalidity", type=uid_number, help="UIDVALIDITY reported by SELECT")
    args = parser.parse_args()
    oauth_payload = (
        f"user=user@example.com\x01auth=Bearer {args.oauth_token}\x01\x01".encode()
        if args.oauth_token else None
    )

    if args.message_count is None:
        messages = {
            10: message("First message", "Alpha Sender <alpha@example.com>", "<p>First message body</p>",
                        hour=9, flags="\\Seen \\Flagged"),
            20: message("Second message", "Beta Sender <beta@example.com>", "<p>Hello from =E8=BD=BB=E9=82=AE</p>",
                        flags="\\Answered", encoding="quoted-printable"),
        }
    else:
        if args.message_count < 0:
            parser.error("--message-count must be nonnegative")
        messages = {uid: bulk_message(uid) for uid in range(1, args.message_count + 1)}

    uidnext = max(messages, default=0) + 1
    if not set(args.remove_uids) <= messages.keys():
        parser.error("--remove-uids must refer to existing messages")
    if any(uid < uidnext for uid in args.add_uids):
        parser.error("--add-uids must exceed the initial highest UID")
    keep_listening = bool(args.remove_uids or args.add_uids or args.next_uidvalidity)
    updated_messages = messages.copy()
    for uid in set(args.remove_uids):
        del updated_messages[uid]
    updated_messages.update((uid, bulk_message(uid)) for uid in args.add_uids)
    updated_uidnext = max(uidnext, max(updated_messages, default=0) + 1)
    updated_uidvalidity = args.next_uidvalidity or args.uidvalidity

    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certfile=args.certfile, keyfile=args.keyfile)
    log = args.command_log.open("w") if args.command_log else nullcontext()
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server, log as transcript:
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind(("127.0.0.1", args.port))
        server.listen(1)
        print(f"PORT {server.getsockname()[1]}", flush=True)
        for session in count(1):
            selected = (messages, args.uidvalidity, uidnext) if session == 1 else (
                updated_messages, updated_uidvalidity, updated_uidnext
            )
            connection, _ = server.accept()
            with connection:
                connection.settimeout(20)
                try:
                    with context.wrap_socket(connection, server_side=True) as sock:
                        serve(sock, *selected, session, transcript, args.split_body_responses,
                              oauth_payload, not args.no_sasl_ir,
                              args.supports_move, not args.no_trash,
                              args.trash_literal, args.select_read_only,
                              args.select_uidvalidity)
                except (ssl.SSLError, ConnectionError, TimeoutError):
                    pass
            if not keep_listening:
                break


if __name__ == "__main__":
    main()
