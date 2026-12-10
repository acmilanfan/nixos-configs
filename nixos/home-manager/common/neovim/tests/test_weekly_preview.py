import datetime as dt
import importlib.util
import io
import json
import pathlib
import unittest
import urllib.error
from zoneinfo import ZoneInfo


HELPER = pathlib.Path(__file__).resolve().parents[1] / "lua/plugins/org/weekly_preview.py"
SPEC = importlib.util.spec_from_file_location("weekly_preview", HELPER)
preview = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(preview)
OWNER = "12345678-1234-4123-8123-123456789abc"
MONDAY = dt.date(2026, 11, 30)
ZONE = ZoneInfo("Europe/Berlin")


def event(n, title, start=None, **fields):
    return dict(id=f"00000000-0000-4000-8000-{n:012d}", owner=OWNER, title=title,
                task=True, done=False, start=start, end=start, tags=[{"name": "this"}], **fields)


class Transport:
    def __init__(self, pages):
        self.pages = iter(pages)
        self.calls = []

    def open(self, request, timeout):
        self.calls.append((request.get_method(), request.full_url, request.get_header("Authorization"),
                           json.loads(request.data), timeout))
        page = next(self.pages)
        if isinstance(page, int):
            raise urllib.error.HTTPError(request.full_url, page, "do not expose server details", {}, io.BytesIO())
        # The backend converts "" to NULL; scheduled search concatenates that
        # inside ILIKE without the NULL shortcut used by the todo endpoint.
        if request.full_url.endswith("/events/search") and not json.loads(request.data)["query"]:
            page = {"totalPages": 0, "results": []}
        return FakeResponse(json.dumps(page).encode())


class FakeResponse:
    def __init__(self, body):
        self.body = body

    def read(self, _):
        return self.body

    def __enter__(self):
        return self

    def __exit__(self, *_):
        pass


def page(count, *events):
    return {"totalPages": count, "results": events}


class WeeklyPreviewTests(unittest.TestCase):
    def test_paged_reads_and_ranked_candidates(self):
        scheduled = [
            event(1, "outside", "2026-12-06T23:00:00Z"),
            event(2, "2 second", "2026-11-29T23:00:00Z", fullDay=True, timezone="Europe/Berlin"),
            event(3, "1 Zebra", "2026-11-29T23:00:00Z"),
            event(4, "1 alpha", "2026-11-29T23:00:00Z"),
            event(5, "Unnumbered", "2026-11-29T23:00:00Z"),
        ]
        scheduled.extend([
            {**event(6, "done", "2026-11-29T23:00:00Z"), "done": True},
            {**event(7, "partner", "2026-11-29T23:00:00Z"), "owner": "someone-else"},
            event(8, "recurrence", "2026-11-29T23:00:00Z", recurrence={"id": "r"}),
        ])
        transport = Transport([page(2, *scheduled[:3]), page(2, *scheduled[3:]),
                               page(2, event(9, "2 backlog")),
                               page(2, {**event(10, "wrong tag"), "tags": [{"name": "next"}]})])
        rows = preview.live_candidates("https://example.test/api", OWNER, "fixture.token.only",
                                       MONDAY, ZONE, transport)
        self.assertEqual([(r["title"], r["day"]) for r in rows], [
            ("1 alpha", "2026-11-30"), ("1 Zebra", "2026-11-30"), ("2 second", "2026-11-30"),
            ("Unnumbered", "2026-11-30"), ("2 backlog", None),
        ])
        self.assertEqual([(method, url, token, body["userId"], body["page"])
                          for method, url, token, body, _ in transport.calls], [
            ("POST", "https://example.test/api/events/search", "Bearer fixture.token.only", OWNER, 1),
            ("POST", "https://example.test/api/events/search", "Bearer fixture.token.only", OWNER, 2),
            ("POST", "https://example.test/api/events/todos", "Bearer fixture.token.only", OWNER, 1),
            ("POST", "https://example.test/api/events/todos", "Bearer fixture.token.only", OWNER, 2),
        ])

    def test_all_day_stays_on_its_original_date(self):
        # Monday in Tokyo, Sunday evening in Berlin.
        rows = preview.select_candidates([
            event(1, "Tokyo all-day", "2026-11-29T15:00:00Z", fullDay=True, timezone="Asia/Tokyo"),
            event(2, "same instant, timed", "2026-11-29T15:00:00Z"),
        ], OWNER, MONDAY, ZONE)
        self.assertEqual([(r["title"], r["day"]) for r in rows], [("Tokyo all-day", "2026-11-30")])

    def test_paged_search_stops_after_dates_prove_no_more_candidates(self):
        transport = Transport([page(2000, event(1, "ancient", "2020-01-01T00:00:00Z")), page(0)])
        self.assertEqual(preview.live_candidates("https://example.test", OWNER, "fixture.token.only",
                                                MONDAY, ZONE, transport), [])
        self.assertEqual(len(transport.calls), 2)

    def test_refuses_redirect_expired_auth_and_incomplete_search(self):
        for pages, message, max_pages in [
            ([401], "expired", 3), ([302], "redirect", 3),
            ([page(2, event(1, "first"))], "page limit", 1),
            ([{"unexpected": "response body"}], "Invalid Weekenduo response", 3),
            ([page(2)], "Invalid Weekenduo response", 3),
        ]:
            with self.subTest(pages=pages):
                transport = Transport(pages)
                with self.assertRaisesRegex(preview.PreviewError, message):
                    preview.live_candidates("https://example.test", OWNER, "fixture.token.only",
                                            MONDAY, ZONE, transport, max_pages=max_pages)
                self.assertEqual(len(transport.calls), 1)
        handler = preview.NoRedirect()
        self.assertIsNone(handler.redirect_request(None, None, 302, "", {}, "https://elsewhere.test"))

    def test_offline_snapshot_preserves_as_of_and_checks_identity(self):
        doc = {"version": 1, "as_of": "2026-11-29T15:00:00Z", "owner": OWNER, "events": [event(1, "one")]}
        data = preview.snapshot_candidates(doc, OWNER, MONDAY, ZONE)
        self.assertEqual(data["source"], "snapshot")
        self.assertEqual(data["as_of"], "2026-11-29T15:00:00Z")
        self.assertEqual(data["candidates"][0]["title"], "one")
        with self.assertRaises(preview.PreviewError):
            preview.snapshot_candidates(doc, "00000000-0000-4000-8000-000000000001", MONDAY, ZONE)

    def test_go_omits_only_zero_total_and_uses_variable_timestamp_precision(self):
        empty = {"currentPage": 1, "results": []}
        self.assertEqual(preview.live_candidates("https://example.test", OWNER, "fixture.token.only",
                                                MONDAY, ZONE, Transport([empty, empty])), [])
        self.assertEqual(preview.instant("2026-11-29T23:00:00.1234Z").microsecond, 123400)
        self.assertEqual(preview.instant("2026-11-29T23:00:00.123456789+01:00").microsecond, 123456)

    def test_repeated_event_across_pages_is_not_partial_success(self):
        item = event(1, "One", "2026-11-30T09:00:00Z")
        transport = Transport([{**page(2, item), "currentPage": 1}, {**page(2, item), "currentPage": 2}])
        with self.assertRaisesRegex(preview.PreviewError, "Repeated Weekenduo event"):
            preview.live_candidates("https://example.test", OWNER, "fixture.token.only", MONDAY, ZONE, transport)
        self.assertEqual(len(transport.calls), 2)

    def test_non_https_or_invalid_token_fails_before_network(self):
        for url, token in [("http://example.test", "fixture.token.only"),
                           ("https://example.test", "x\r\nExample: foo")]:
            transport = Transport([])
            with self.assertRaises(preview.PreviewError):
                preview.live_candidates(url, OWNER, token, MONDAY, ZONE, transport)
            self.assertEqual(transport.calls, [])
