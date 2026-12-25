import json
import tempfile
import threading
import unittest
from contextlib import closing
from datetime import date, timedelta
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from wsgiref.simple_server import make_server

from backend.wristlist import LocalHandler, ROOT, WristList, load_catalog

PASSWORD = "festival-test-password"
PAST = "catalog-edc-las-vegas-2026"
FUTURE = "catalog-movement-detroit-2027"


class CommunityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        path = Path(self.temp.name)
        catalog = list(load_catalog(ROOT / "catalog.json").values())
        future = next(value for value in catalog if value["id"] == FUTURE)
        future["start"] = (date.today() + timedelta(days=30)).isoformat()
        future["end"] = (date.today() + timedelta(days=32)).isoformat()
        (path / "catalog.json").write_text(json.dumps(catalog))
        self.app = WristList(path / "test.sqlite", path / "catalog.json")
        self.http = make_server("127.0.0.1", 0, self.app, handler_class=LocalHandler)
        self.addCleanup(self.http.server_close)
        self.worker = threading.Thread(target=self.http.serve_forever, daemon=True)
        self.worker.start()
        self.addCleanup(self.worker.join, 5)
        self.addCleanup(self.http.shutdown)
        self.url = f"http://127.0.0.1:{self.http.server_port}/v1/action"

    def send(self, action, token=None, expected=200, **fields):
        payload = json.dumps(dict(action=action, **fields)).encode()
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        request = Request(self.url, payload, headers)
        try:
            response = urlopen(request, timeout=5)
        except HTTPError as error:
            response = error
        with response:
            result = json.load(response)
            self.assertEqual(response.status, expected, result)
            self.assertEqual(response.headers["Cache-Control"], "no-store")
        return result

    def register(self, handle):
        reply = self.send("register", handle=handle, password=PASSWORD, name=handle.capitalize())
        return reply["token"], reply["account"]["id"]

    def settings(self, token, **flags):
        defaults = dict(name="Festival person", bio="I like late sets.",
                        discoverable=False, attendance=False, reviews=False, plans=False)
        self.send("profile", token, **(defaults | flags))

    @staticmethod
    def memory(edition=PAST):
        return dict(edition=edition, status="attended", rank=1, attended="2026-05-16",
                    review=dict(notes="Stayed to the end.", sets=["Underworld"], score=8.0))

    def test_sessions_are_private_expire_and_revoke_independently(self):
        token, account = self.register("example")
        self.send("me", expected=401)
        self.send("register", expected=409, handle="Example", password=PASSWORD, name="Duplicate")
        self.send("login", expected=401, handle="example", password="wrong-password")
        second = self.send("login", handle="example", password=PASSWORD)["token"]
        self.assertEqual(self.send("me", second)["account"]["id"], account)
        with closing(self.app.connect()) as db, db:
            for row in db.execute("SELECT token FROM sessions"):
                self.assertNotIn(row["token"], (token.encode(), second.encode()))
            db.execute("UPDATE sessions SET expires=0 WHERE expires=(SELECT MIN(expires) FROM sessions)")
        self.send("me", token, expected=401)
        # A new session after expiry is usable and revocation is immediate.
        fresh = self.send("login", handle="example", password=PASSWORD)["token"]
        self.send("logout", fresh)
        self.send("me", fresh, expected=401)

    def test_account_scoped_sync_idempotence_and_conflict(self):
        token, _ = self.register("writer")
        other, other_account = self.register("other")
        entry = self.memory()
        first = self.send("putJournal", token, revision=0, entries=[entry], account=other_account)
        self.assertEqual(first["revision"], 1)
        self.assertEqual(self.send("putJournal", token, revision=0, entries=[entry])["revision"], 1)
        self.assertEqual(self.send("journal", other, account=other_account)["entries"], [])
        second_device = self.send("login", handle="writer", password=PASSWORD)["token"]
        self.assertEqual(self.send("journal", second_device)["entries"][0]["review"]["notes"], "Stayed to the end.")
        self.send("putJournal", second_device, revision=1, entries=[])
        self.assertEqual(self.send("putJournal", token, expected=409, revision=1, entries=[entry])["code"], "sync_conflict")
        self.assertEqual(self.send("journal", token)["entries"], [])

    def test_privacy_is_independent_and_blocks_apply_in_both_directions(self):
        alice, a = self.register("alice")
        bob, b = self.register("bob")
        self.assertEqual(self.send("search", alice, query="bob")["people"], [])
        self.send("person", alice, expected=404, target=b)
        self.settings(alice, discoverable=True)
        self.settings(bob, discoverable=True, reviews=True)
        self.assertEqual(self.send("search", alice, query="Bo")["people"][0]["id"], b)
        reviewed = self.memory()
        reviewed["review"].update(lineup=9, vibe=7)
        detail_only = dict(edition="catalog-ultra-miami-2026", status="attended", rank=2,
                           review=dict(lineup=10, vibe=8))
        self.send("putJournal", bob, revision=0, entries=[reviewed, detail_only,
                  dict(edition=FUTURE, status="going", rank=0)])
        self.send("follow", alice, target=b, following=True)
        self.send("follow", alice, target=b, following=True)
        self.assertEqual(self.send("feed", alice)["activity"], [])
        self.send("follow", bob, target=a, following=True)
        item = self.send("editionActivity", alice, edition=PAST)["activity"][0]
        self.assertIsNone(item["status"])
        self.assertIsNone(item["rank"])
        self.assertEqual(item["review"], dict(notes="Stayed to the end.", sets=["Underworld"], score=8.0))
        self.assertEqual(self.send("editionActivity", alice, edition=detail_only["edition"])["activity"], [])
        own = {entry["edition"]: entry for entry in self.send("journal", bob)["entries"]}
        self.assertEqual(own[PAST]["review"]["lineup"], 9)
        self.assertEqual(own[detail_only["edition"]]["review"]["vibe"], 8)
        self.assertEqual(self.send("editionActivity", alice, edition=FUTURE)["activity"], [])
        self.settings(bob, discoverable=True, attendance=True, plans=True)
        attendance = self.send("editionActivity", alice, edition=PAST)["activity"][0]
        self.assertEqual(attendance["rank"], 1)
        self.assertIsNone(attendance["review"])
        self.assertEqual(self.send("editionActivity", alice, edition=FUTURE)["activity"][0]["status"], "going")
        self.send("report", alice, target=b, edition=PAST, reason="Local reporting test")
        self.send("report", alice, target=b, edition=PAST, reason="Duplicate")
        self.send("follow", alice, target=b, following=False)
        self.assertEqual(self.send("feed", alice)["activity"], [])
        self.send("follow", alice, target=b, following=True)
        self.send("block", alice, target=b)
        self.send("block", alice, target=b)
        self.assertEqual(self.send("search", bob, query="alice")["people"], [])
        self.send("person", bob, expected=404, target=a)
        self.assertEqual(self.send("feed", alice)["activity"], [])
        self.assertEqual(self.send("blocked", alice)["blocked"], [{"handle": "bob", "id": b}])
        self.send("unblock", alice, target=b)
        self.assertFalse(self.send("person", alice, target=b)["mutual"])
        with closing(self.app.connect()) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM reports").fetchone()[0], 1)

    def test_invalid_editions_are_rejected_and_suggestions_stay_in_queue(self):
        token, _ = self.register("cataloguer")
        editions = self.send("catalog")["editions"]
        self.assertGreater(len(editions), 8)
        entry = self.memory()
        self.send("putJournal", token, expected=400, revision=0, entries=[entry, entry])
        self.send("putJournal", token, expected=400, revision=0, entries=[self.memory(FUTURE)])
        self.send("putJournal", token, expected=400, revision=0, entries=[self.memory("catalog-invented")])
        self.send("eventRequest", token, expected=400, name="Bad source", source="http://example.test")
        self.send("eventRequest", token, name="Suggest an edition", source="https://example.test")
        self.send("eventRequest", token, name="Suggest an edition", source="https://example.test")
        self.assertEqual(self.send("catalog")["editions"], editions)
        self.assertEqual(self.send("journal", token)["revision"], 0)
        with closing(self.app.connect()) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM event_requests").fetchone()[0], 1)

    def test_manual_entry_is_private_and_deletion_removes_server_data(self):
        token, account = self.register("journal")
        other, other_account = self.register("friend")
        for value in (token, other):
            self.settings(value, discoverable=True, attendance=True, reviews=True)
        self.send("follow", token, target=other_account, following=True)
        self.send("follow", other, target=account, following=True)
        entry = self.memory("14fdbbc6-4ff2-4603-8e10-4c3dd08cc20a")
        entry["manual"] = dict(name="Private entry", year=2026)
        self.send("putJournal", token, revision=0, entries=[entry])
        self.assertEqual(self.send("feed", other)["activity"], [])
        self.assertEqual(self.send("journal", token)["entries"][0]["manual"]["name"], "Private entry")
        self.send("deleteAccount", token, expected=403, password="wrong-password")
        self.send("deleteAccount", token, password=PASSWORD)
        self.send("me", token, expected=401)
        self.send("person", other, target=account, expected=404)
        with closing(self.app.connect()) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM journal").fetchone()[0], 0)

    def test_client_address_only_uses_an_explicitly_trusted_proxy(self):
        headers = {"REMOTE_ADDR": "127.0.0.1", "HTTP_X_WRISTLIST_CLIENT_IP": "192.0.2.10"}
        self.assertEqual(self.app.client_address(headers), "127.0.0.1")
        self.app.trust_loopback_proxy = True
        self.assertEqual(self.app.client_address(headers), "192.0.2.10")
        self.assertEqual(self.app.client_address(headers | {"REMOTE_ADDR": "192.0.2.11"}), "192.0.2.11")
        self.assertEqual(self.app.client_address(headers | {"HTTP_X_WRISTLIST_CLIENT_IP": "invalid"}), "127.0.0.1")


if __name__ == "__main__":
    unittest.main()
