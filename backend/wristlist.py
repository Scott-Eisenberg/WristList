"""WristList JSON API. Run its WSGI callable behind a TLS proxy outside development."""
import hashlib
import hmac
import ipaddress
import json
import math
import os
import re
import secrets
import sqlite3
import threading
import time
import unicodedata
import uuid
from collections import OrderedDict
from contextlib import closing
from datetime import date, timedelta
from http import HTTPStatus
from pathlib import Path
from urllib.parse import urlsplit
from wsgiref.simple_server import WSGIRequestHandler, make_server

ROOT = Path(__file__).resolve().parent
MAX_BODY = 2 * 1024 * 1024
HANDLE = re.compile(r"[a-z0-9_]{3,24}\Z")
EDITION = re.compile(r"[a-zA-Z0-9-]{1,100}\Z")
TOKEN = re.compile(r"[A-Za-z0-9_-]{43}\Z")
FLAGS = ("discoverable", "attendance", "reviews", "plans")
STATUSES = ("none", "saved", "wantToGo", "going", "attended")


class APIError(Exception):
    def __init__(self, status, code, message):
        self.status, self.code, self.message = status, code, message


def invalid(message="Check the information and try again."):
    return APIError(400, "invalid_input", message)


def unavailable():
    return APIError(404, "unavailable", "This account or edition is unavailable.")


def text(data, key, maximum, minimum=0):
    value = data.get(key, "")
    if not isinstance(value, str):
        raise invalid()
    value = value.strip()
    if not minimum <= len(value) <= maximum:
        raise invalid(f"{key.capitalize()} must contain {minimum}–{maximum} characters.")
    if any(unicodedata.category(char) == "Cs" for char in value):
        raise invalid()
    return value


def parsed_day(value):
    if value is None:
        return None
    if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        raise invalid("Use calendar dates in YYYY-MM-DD format.")
    try:
        return date.fromisoformat(value)
    except ValueError:
        raise invalid("Choose a valid calendar date.") from None


def identifier(value):
    try:
        return str(uuid.UUID(value))
    except (ValueError, TypeError, AttributeError):
        raise invalid() from None


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


def password_hash(password, salt):
    return hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, 600_000)


def profile(row, own=False):
    result = {key: row[key] for key in ("id", "handle", "name", "bio")}
    if own:
        result.update({key: bool(row[key]) for key in FLAGS})
    return result


class RateLimit:
    def __init__(self):
        self.buckets = OrderedDict()
        self.lock = threading.Lock()

    def check(self, key, limit, period):
        now = time.monotonic()
        with self.lock:
            start, count = self.buckets.get(key, (now, 0))
            if now - start >= period:
                start, count = now, 0
            if count >= limit:
                raise APIError(429, "rate_limit", "Too many requests. Try again later.")
            self.buckets[key] = start, count + 1
            self.buckets.move_to_end(key)
            if len(self.buckets) > 8192:
                self.buckets.popitem(last=False)


class WristList:
    def __init__(self, database, catalog_path=ROOT / "catalog.json", trust_loopback_proxy=False):
        self.database = str(database)
        self.catalog = load_catalog(catalog_path)
        self.trust_loopback_proxy = trust_loopback_proxy
        self.limiter = RateLimit()
        self.auth_slots = threading.BoundedSemaphore(2)
        with closing(self.connect()) as db:
            db.execute("PRAGMA journal_mode = WAL")
            db.executescript((ROOT / "schema.sql").read_text())

    def connect(self):
        db = sqlite3.connect(self.database, timeout=5)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys = ON")
        return db

    def __call__(self, env, respond):
        try:
            if env["REQUEST_METHOD"] != "POST" or env["PATH_INFO"] != "/v1/action":
                raise APIError(404, "not_found", "Unknown endpoint.")
            if env.get("CONTENT_TYPE", "").split(";", 1)[0] != "application/json":
                raise APIError(415, "invalid_type", "Send JSON.")
            length = int(env.get("CONTENT_LENGTH") or "0")
            if not 0 < length <= MAX_BODY:
                raise APIError(413, "invalid_size", "Request is empty or too large.")
            self.limiter.check(("request", self.client_address(env)), 240, 60)
            try:
                body = json.loads(env["wsgi.input"].read(length).decode("utf-8"))
            except (ValueError, UnicodeError, RecursionError):
                raise invalid("Invalid JSON request.") from None
            if not isinstance(body, dict):
                raise invalid()
            result = self.dispatch(body, env)
            status = 200
        except APIError as error:
            status, result = error.status, {"code": error.code, "message": error.message}
        except (ValueError, UnicodeError):
            status, result = 400, {"code": "invalid_input", "message": "Invalid request."}
        except sqlite3.OperationalError:
            status, result = 503, {"code": "storage_unavailable", "message": "Storage is temporarily unavailable."}
        payload = encoded(result).encode("utf-8")
        headers = [("Content-Type", "application/json; charset=utf-8"),
                   ("Content-Length", str(len(payload))), ("Cache-Control", "no-store"),
                   ("X-Content-Type-Options", "nosniff")]
        if status == 429:
            headers.append(("Retry-After", "60"))
        respond(f"{status} {HTTPStatus(status).phrase}", headers)
        return [payload]

    def dispatch(self, body, env):
        action = body.get("action")
        if action == "catalog":
            return {"editions": list(self.catalog.values())}
        if action in ("register", "login"):
            return self.authenticate(action, body, self.client_address(env))
        actions = {
            "me": self.me, "logout": self.logout, "profile": self.update_profile,
            "search": self.search, "person": self.person, "follow": self.follow,
            "block": self.block, "unblock": self.unblock, "blocked": self.blocked_accounts,
            "feed": self.activity, "editionActivity": self.activity,
            "report": self.report, "journal": self.get_journal, "deleteAccount": self.delete_account,
            "putJournal": self.put_journal, "eventRequest": self.event_request,
        }
        if not isinstance(action, str) or action not in actions:
            raise APIError(404, "not_found", "Unknown action.")
        writes = {"logout", "profile", "follow", "block", "unblock", "report", "putJournal",
                  "eventRequest", "deleteAccount"}
        with closing(self.connect()) as db, db:
            # Resolve the session and visibility in the same database snapshot as the operation.
            db.execute("BEGIN IMMEDIATE" if action in writes else "BEGIN")
            token = env.get("HTTP_AUTHORIZATION", "").removeprefix("Bearer ")
            if not TOKEN.fullmatch(token) or not env.get("HTTP_AUTHORIZATION", "").startswith("Bearer "):
                raise APIError(401, "expired_session", "Sign in to continue.")
            digest = hashlib.sha256(token.encode("ascii")).digest()
            row = db.execute("""SELECT a.* FROM accounts a JOIN sessions s ON s.account=a.id
                WHERE s.token=? AND s.expires>? AND a.disabled=0""", (digest, int(time.time()))).fetchone()
            if row is None:
                raise APIError(401, "expired_session", "Sign in again to continue.")
            if action == "logout":
                return self.logout(db, digest)
            if action == "editionActivity":
                edition = body.get("edition")
                if not isinstance(edition, str) or edition not in self.catalog:
                    raise unavailable()
            return actions[action](db, row, body)

    def client_address(self, env):
        peer = env.get("REMOTE_ADDR", "")
        if self.trust_loopback_proxy and peer in ("127.0.0.1", "::1"):
            try:
                return str(ipaddress.ip_address(env.get("HTTP_X_WRISTLIST_CLIENT_IP", "")))
            except ValueError:
                pass
        return peer

    def authenticate(self, action, body, address):
        handle = text(body, "handle", 24, 3).lower()
        password = body.get("password")
        if not HANDLE.fullmatch(handle):
            raise invalid("Use 3–24 letters, numbers, or underscores for the username.")
        if not isinstance(password, str) or not 12 <= len(password) <= 128:
            raise invalid("Use a password with 12–128 characters.")
        self.limiter.check(("auth-ip", address), 24, 60)
        self.limiter.check(("auth-account", handle), 8, 60)
        with self.auth_slots, closing(self.connect()) as db, db:
            if action == "register":
                name = text(body, "name", 80, 1)
                salt = secrets.token_bytes(16)
                digest = password_hash(password, salt)
                account = str(uuid.uuid4())
                try:
                    db.execute("INSERT INTO accounts(id,handle,password,salt,name) VALUES(?,?,?,?,?)",
                               (account, handle, digest, salt, name))
                except sqlite3.IntegrityError:
                    raise APIError(409, "handle_taken", "That username is unavailable.") from None
                row = db.execute("SELECT * FROM accounts WHERE id=?", (account,)).fetchone()
            else:
                row = db.execute("SELECT * FROM accounts WHERE handle=?", (handle,)).fetchone()
                salt = row["salt"] if row else bytes(16)
                compare = row["password"] if row else bytes(32)
                matches = hmac.compare_digest(password_hash(password, salt), compare)
                if not matches or row is None or row["disabled"]:
                    raise APIError(401, "invalid_login", "Username or password is incorrect.")
            now = int(time.time())
            # Recheck moderation state under the write lock before issuing a session.
            if not db.in_transaction:
                db.execute("BEGIN IMMEDIATE")
            active = db.execute("SELECT disabled FROM accounts WHERE id=?", (row["id"],)).fetchone()
            if active is None or active["disabled"]:
                raise APIError(401, "invalid_login", "Username or password is incorrect.")
            token = secrets.token_urlsafe(32)
            db.execute("DELETE FROM sessions WHERE expires<=?", (now,))
            db.execute("""DELETE FROM sessions WHERE token IN
                (SELECT token FROM sessions WHERE account=? ORDER BY expires DESC LIMIT -1 OFFSET 9)""", (row["id"],))
            db.execute("INSERT INTO sessions VALUES(?,?,?)",
                       (hashlib.sha256(token.encode("ascii")).digest(), row["id"], now + 30 * 86400))
            return {"token": token, "account": profile(row, own=True)}

    def me(self, db, actor, body):
        return {"account": profile(actor, own=True)}

    def logout(self, db, digest):
        db.execute("DELETE FROM sessions WHERE token=?", (digest,))
        return {}

    def delete_account(self, db, actor, body):
        self.limiter.check(("delete-account", actor["id"]), 5, 3600)
        password = body.get("password")
        if not isinstance(password, str) or not 12 <= len(password) <= 128:
            raise invalid("Enter your account password.")
        if not hmac.compare_digest(password_hash(password, actor["salt"]), actor["password"]):
            raise APIError(403, "invalid_password", "Password is incorrect.")
        db.execute("DELETE FROM accounts WHERE id=?", (actor["id"],))
        return {}

    def update_profile(self, db, actor, body):
        name, bio = text(body, "name", 80, 1), text(body, "bio", 500)
        if any(type(body.get(flag)) is not bool for flag in FLAGS):
            raise invalid()
        db.execute("""UPDATE accounts SET name=?,bio=?,discoverable=?,attendance=?,reviews=?,plans=?
                    WHERE id=?""", (name, bio, *(body[flag] for flag in FLAGS), actor["id"]))
        return self.me(db, db.execute("SELECT * FROM accounts WHERE id=?", (actor["id"],)).fetchone(), body)

    def search(self, db, actor, body):
        query = text(body, "query", 80).lstrip("@").lower()
        if len(query) < 2:
            return {"people": []}
        query = query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        rows = db.execute("""SELECT a.* FROM accounts a WHERE a.id<>? AND a.discoverable=1 AND a.disabled=0
            AND (a.handle LIKE ? ESCAPE '\\' OR lower(a.name) LIKE ? ESCAPE '\\')
            AND NOT EXISTS (SELECT 1 FROM blocks b
                WHERE (b.owner=? AND b.target=a.id) OR (b.owner=a.id AND b.target=?))
            ORDER BY a.handle LIMIT 30""", (actor["id"], query + "%", "%" + query + "%", actor["id"], actor["id"]))
        return {"people": [profile(row) for row in rows]}

    def visible_person(self, db, actor, target):
        row = db.execute("""SELECT a.* FROM accounts a WHERE a.id=? AND a.discoverable=1 AND a.disabled=0
            AND NOT EXISTS (SELECT 1 FROM blocks b
                WHERE (b.owner=? AND b.target=a.id) OR (b.owner=a.id AND b.target=?))""",
                         (target, actor, actor)).fetchone()
        if row is None or target == actor:
            raise unavailable()
        return row

    def person(self, db, actor, body):
        owner = actor["id"]
        target = identifier(body.get("target"))
        row = self.visible_person(db, owner, target)
        forward = db.execute("SELECT 1 FROM follows WHERE viewer=? AND target=?", (owner, target)).fetchone()
        reverse = db.execute("SELECT 1 FROM follows WHERE viewer=? AND target=?", (target, owner)).fetchone()
        return {"person": profile(row), "following": bool(forward), "mutual": bool(forward and reverse),
                "activity": self.visible_activity(db, owner, target=target)}

    def follow(self, db, actor, body):
        owner, target = actor["id"], identifier(body.get("target"))
        following = body.get("following")
        if type(following) is not bool or owner == target:
            raise invalid()
        if following:
            self.visible_person(db, owner, target)
            self.limiter.check(("follow", owner), 60, 3600)
            db.execute("INSERT OR IGNORE INTO follows VALUES(?,?)", (owner, target))
        else:
            db.execute("DELETE FROM follows WHERE viewer=? AND target=?", (owner, target))
        return {}

    def block(self, db, actor, body):
        owner, target = actor["id"], identifier(body.get("target"))
        if owner == target:
            raise invalid()
        existing = db.execute("SELECT 1 FROM blocks WHERE owner=? AND target=?", (owner, target)).fetchone()
        if existing:
            return {}
        self.visible_person(db, owner, target)
        db.execute("INSERT INTO blocks VALUES(?,?)", (owner, target))
        db.execute("DELETE FROM follows WHERE (viewer=? AND target=?) OR (viewer=? AND target=?)",
                   (owner, target, target, owner))
        return {}

    def unblock(self, db, actor, body):
        db.execute("DELETE FROM blocks WHERE owner=? AND target=?", (actor["id"], identifier(body.get("target"))))
        return {}

    def blocked_accounts(self, db, actor, body):
        rows = db.execute("SELECT a.id,a.handle FROM blocks b JOIN accounts a ON a.id=b.target WHERE b.owner=? ORDER BY a.handle LIMIT 200",
                          (actor["id"],))
        return {"blocked": [dict(row) for row in rows]}

    def activity(self, db, actor, body):
        return {"activity": self.visible_activity(db, actor["id"], edition=body.get("edition") if body["action"] == "editionActivity" else None)}

    def visible_activity(self, db, actor, edition=None, target=None):
        rows = db.execute("""SELECT j.edition,j.payload,j.updated,a.* FROM follows f
            JOIN follows reciprocal ON reciprocal.viewer=f.target AND reciprocal.target=f.viewer
            JOIN journal j ON j.account=f.target JOIN accounts a ON a.id=j.account
            WHERE f.viewer=? AND a.discoverable=1 AND a.disabled=0
            AND (? IS NULL OR j.edition=?) AND (? IS NULL OR a.id=?)
            AND j.edition LIKE 'catalog-%'
            AND NOT EXISTS (SELECT 1 FROM blocks b
                WHERE (b.owner=f.viewer AND b.target=a.id) OR (b.owner=a.id AND b.target=f.viewer))
            AND ((a.attendance=1 AND json_extract(j.payload,'$.status')='attended')
                OR (a.reviews=1 AND (json_extract(j.payload,'$.review.notes')<>''
                    OR json_array_length(j.payload,'$.review.sets')>0
                    OR json_extract(j.payload,'$.review.score') IS NOT NULL))
                OR (a.plans=1 AND json_extract(j.payload,'$.status') IN ('saved','wantToGo','going')))
            ORDER BY j.updated DESC,a.id,j.edition LIMIT 80""", (actor, edition, edition, target, target))
        activity = []
        today = date.today()
        for row in rows:
            entry = json.loads(row["payload"])
            event = self.catalog.get(row["edition"])
            if event is None:
                continue
            status = entry["status"]
            attendance = status == "attended" and row["attendance"]
            plan = status in ("saved", "wantToGo", "going") and row["plans"]
            if plan and parsed_day(event.get("end")) < today:
                plan = False
            stored_review = entry.get("review") if row["reviews"] else None
            review = None
            if stored_review and (stored_review["notes"] or stored_review["sets"] or stored_review["score"] is not None):
                review = {key: stored_review[key] for key in ("notes", "sets", "score")}
            if attendance or plan or review is not None:
                activity.append({"person": profile(row), "edition": event,
                                 "status": status if attendance or plan else None,
                                 "rank": entry.get("rank") if attendance else None,
                                 "review": review, "updated": row["updated"]})
        return activity

    def get_journal(self, db, actor, body):
        rows = db.execute("SELECT payload FROM journal WHERE account=? ORDER BY edition", (actor["id"],))
        return {"revision": actor["revision"], "entries": [json.loads(row["payload"]) for row in rows]}

    def put_journal(self, db, actor, body):
        entries = body.get("entries")
        revision = body.get("revision")
        if type(revision) is not int or revision < 0 or not isinstance(entries, list) or len(entries) > 500:
            raise invalid("Sync supports up to 500 editions per account.")
        account = actor["id"]
        entries = [validate_entry(value, self.catalog) for value in entries]
        incoming = {entry["edition"]: encoded(entry) for entry in entries}
        ranks = sorted(entry["rank"] for entry in entries if entry["status"] == "attended")
        if len(entries) != len(incoming) or ranks != list(range(1, len(ranks) + 1)):
            raise invalid("Each edition and ranking position must be unique.")
        stored = {row["edition"]: row["payload"] for row in db.execute(
            "SELECT edition,payload FROM journal WHERE account=?", (account,))}
        if stored == incoming:
            return {"revision": actor["revision"], "entries": entries}
        if revision != actor["revision"]:
            raise APIError(409, "sync_conflict", "The account journal changed on another device.")
        now = int(time.time())
        for key in stored.keys() - incoming.keys():
            db.execute("DELETE FROM journal WHERE account=? AND edition=?", (account, key))
        for key, value in incoming.items():
            if stored.get(key) != value:
                db.execute("""INSERT INTO journal VALUES(?,?,?,?) ON CONFLICT(account,edition)
                    DO UPDATE SET payload=excluded.payload,updated=excluded.updated""", (account, key, value, now))
        db.execute("UPDATE accounts SET revision=revision+1 WHERE id=?", (account,))
        return {"revision": revision + 1, "entries": entries}

    def report(self, db, actor, body):
        target, owner = identifier(body.get("target")), actor["id"]
        self.visible_person(db, owner, target)
        edition = text(body, "edition", 100)
        if edition and not self.visible_activity(db, owner, edition=edition, target=target):
            raise unavailable()
        reason = text(body, "reason", 500, 3)
        self.limiter.check(("report", owner), 20, 3600)
        db.execute("INSERT OR IGNORE INTO reports VALUES(?,?,?,?,?)",
                   (owner, target, edition, reason, int(time.time())))
        return {}

    def event_request(self, db, actor, body):
        request = {"name": text(body, "name", 120, 1), "notes": text(body, "notes", 500)}
        existing = text(body, "edition", 100)
        if existing and existing not in self.catalog:
            raise unavailable()
        request["edition"] = existing
        request["source"] = text(body, "source", 400)
        if request["source"]:
            check_source(request["source"])
        self.limiter.check(("suggest", actor["id"]), 20, 3600)
        material = " ".join(encoded(request).casefold().split())
        fingerprint = hashlib.sha256(material.encode()).hexdigest()
        db.execute("INSERT OR IGNORE INTO event_requests VALUES(?,?,?,?)",
                   (actor["id"], fingerprint, encoded(request), int(time.time())))
        return {}


def check_source(url):
    try:
        parts = urlsplit(url)
        if parts.scheme != "https" or not parts.hostname or parts.username or parts.password:
            raise invalid("Enter a public HTTPS source link.")
    except ValueError:
        raise invalid("Enter a public HTTPS source link.") from None


def validate_entry(value, catalog):
    if not isinstance(value, dict):
        raise invalid()
    key = text(value, "edition", 100, 1)
    status = value.get("status")
    rank = value.get("rank")
    if not EDITION.fullmatch(key) or status not in STATUSES or type(rank) is not int:
        raise invalid("Invalid edition, attendance, or ranking.")
    if (status == "attended" and not 1 <= rank <= 500) or (status != "attended" and rank != 0):
        raise invalid("Only attended editions can have a rank.")
    manual = value.get("manual")
    if key not in catalog:
        if not isinstance(manual, dict) or identifier(key) != key:
            raise invalid("Unknown catalog edition.")
        manual = validate_manual(manual)
    elif manual is not None:
        raise invalid("Catalog editions cannot be changed from an account.")
    review = value.get("review")
    if review is not None:
        if not isinstance(review, dict) or status != "attended":
            raise invalid("Reviews require attendance.")
        review = validate_review(review)
    attended = parsed_day(value.get("attended"))
    # Date-only records can already be tomorrow in another time zone.
    latest_day = date.today() + timedelta(days=1)
    edition_start = parsed_day((catalog.get(key) or manual or {}).get("start"))
    if attended is not None and (status != "attended" or attended > latest_day):
        raise invalid("Invalid attendance date.")
    if status == "attended" and edition_start and edition_start > latest_day:
        raise invalid("This edition has not started.")
    return {"edition": key, "manual": manual, "status": status, "rank": rank, "review": review,
            "attended": attended.isoformat() if attended else None}


def validate_manual(data):
    model = {field: text(data, field, 120, 1 if field == "name" else 0)
             for field in ("name", "label", "city", "region", "country", "venue", "genre")}
    year = data.get("year")
    start, end = parsed_day(data.get("start")), parsed_day(data.get("end"))
    if type(year) is not int or not 1900 <= year <= 2200:
        raise invalid("Invalid edition year.")
    if (start is None) != (end is None) or start and (start.year != year or start > end):
        raise invalid("Invalid edition date range.")
    return dict(model, year=year, start=start.isoformat() if start else None, end=end.isoformat() if end else None)


def validate_review(data):
    review = {"notes": text(data, "notes", 4000)}
    sets = data.get("sets", [])
    if not isinstance(sets, list) or len(sets) > 100 or any(not isinstance(item, str) for item in sets):
        raise invalid("Invalid favorite sets.")
    review["sets"] = [item.strip() for item in sets if item.strip()]
    if sum(map(len, review["sets"])) > 600 or any(
        unicodedata.category(char) == "Cs" for item in review["sets"] for char in item
    ):
        raise invalid("Favorite sets are limited to 600 characters.")
    for field in ("score", "lineup", "vibe"):
        score = data.get(field)
        if score is not None and (type(score) not in (float, int) or not 0 <= score <= 10 or not math.isfinite(score)):
            raise invalid("Scores must be between 0 and 10.")
        review[field] = float(score) if score is not None else None
    if not review["notes"] and not review["sets"] and all(review[field] is None for field in ("score", "lineup", "vibe")):
        raise invalid("Add something to your review.")
    return review


def load_catalog(path):
    data = json.loads(Path(path).read_text())
    result, identities = {}, set()
    for edition in data:
        key = edition["id"]
        start, end = parsed_day(edition["start"]), parsed_day(edition["end"])
        check_source(edition["source"])
        identity = (edition["series"], start)
        if key in result or identity in identities or not key.startswith("catalog-") or not start or not end or start > end:
            raise ValueError(f"Invalid or duplicate catalog edition: {key}")
        identities.add(identity)
        result[key] = edition
    return result


def app(environ, start_response):
    # WSGI workers construct their own SQLite connections and rate-limit state.
    global application
    if application is None:
        with init_lock:
            if application is None:
                application = WristList(os.environ["WRISTLIST_DATABASE"],
                                       trust_loopback_proxy=os.environ.get("WRISTLIST_TRUST_LOOPBACK_PROXY") == "1")
    return application(environ, start_response)


application = None
init_lock = threading.Lock()


class LocalHandler(WSGIRequestHandler):
    def log_message(self, format, *args):
        pass


def main():
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--database", required=True, help="Path to the SQLite database")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--moderation", choices=("reports", "event-requests"))
    parser.add_argument("--disable", metavar="HANDLE")
    args = parser.parse_args()
    os.umask(0o077)
    server = WristList(args.database)
    if args.moderation:
        table = {"reports": "reports", "event-requests": "event_requests"}[args.moderation]
        with closing(server.connect()) as db:
            print(encoded([dict(row) for row in db.execute(f"SELECT * FROM {table} ORDER BY created DESC LIMIT 200")]))
    elif args.disable:
        with closing(server.connect()) as db, db:
            account = db.execute("SELECT id FROM accounts WHERE handle=?", (args.disable.lower(),)).fetchone()
            if account is None:
                parser.error("Unknown username.")
            db.execute("UPDATE accounts SET disabled=1 WHERE id=?", (account["id"],))
            db.execute("DELETE FROM sessions WHERE account=?", (account["id"],))
    else:
        with make_server("127.0.0.1", args.port, server, handler_class=LocalHandler) as http:
            print(f"WristList API listening on http://127.0.0.1:{http.server_port}", flush=True)
            http.serve_forever()


if __name__ == "__main__":
    main()
