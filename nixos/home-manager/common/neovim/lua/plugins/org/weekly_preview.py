"""Read the Weekenduo weekly candidate set; never write to either system."""

import argparse
import datetime as dt
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


class PreviewError(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


MAX_BYTES = 4 * 1024 * 1024


def instant(value):
    try:
        value = re.sub(r"(\.\d+)(?=Z$|[+-]\d\d:\d\d$)",
                       lambda match: "." + match[1][1:7].ljust(6, "0"), value)
        result = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
        if result.utcoffset() is not None:
            return result
    except (ValueError, AttributeError, TypeError):
        pass
    raise PreviewError("Invalid Weekenduo timestamp")


def event_id(value):
    try:
        return str(uuid.UUID(value))
    except (ValueError, AttributeError, TypeError):
        raise PreviewError("Invalid Weekenduo ID") from None


def select_candidates(events, owner, monday, zone):
    rows = {}
    end = monday + dt.timedelta(days=7)
    for event in events:
        if not isinstance(event, dict):
            raise PreviewError("Invalid Weekenduo response")
        if event.get("owner") != owner or event.get("task") is not True or event.get("done") is True:
            continue
        if event.get("recurrence") is not None or event.get("recurrenceId"):
            continue
        day = None
        if event.get("start"):
            event_zone = zone
            if event.get("fullDay") and event.get("timezone"):
                try:
                    event_zone = ZoneInfo(event["timezone"])
                except (ZoneInfoNotFoundError, ValueError, TypeError):
                    raise PreviewError("Invalid timezone on an all-day Weekenduo task") from None
            day = instant(event["start"]).astimezone(event_zone).date()
            if not monday <= day < end:
                continue
        elif event.get("end") or not any(
            isinstance(tag, dict) and str(tag.get("name", "")).lower() == "this"
            for tag in event.get("tags") or []
        ):
            continue
        ident = event_id(event.get("id"))
        title = event.get("title")
        if not isinstance(title, str):
            raise PreviewError("Invalid Weekenduo title")
        rows[ident] = {"id": ident, "title": " ".join(title.split()), "day": day.isoformat() if day else None}

    def order(row):
        rank = re.match(r"^([1-9])\s", row["title"])
        return (row["day"] or "9999", int(rank[1]) if rank else 10, row["title"].casefold(), row["id"])

    return sorted(rows.values(), key=order)


def decode(raw):
    if len(raw) > MAX_BYTES:
        raise PreviewError("Weekenduo response exceeds size limit")
    try:
        return json.loads(raw)
    except (ValueError, UnicodeError, RecursionError):
        raise PreviewError("Invalid Weekenduo response") from None


def live_candidates(base, owner, token, monday, zone, opener=None, *, max_pages=300):
    try:
        url = urllib.parse.urlsplit(base)
        valid_url = (url.scheme == "https" and url.hostname and url.username is None and not url.query
                     and not url.fragment and not re.search(r"[\s\\]", base))
    except ValueError:
        valid_url = False
    if not valid_url:
        raise PreviewError("Set WD_API_URL to the trusted Weekenduo HTTPS API base")
    owner = event_id(owner)
    if not re.fullmatch(r"[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+", token):
        raise PreviewError("Provide a valid signed-in Supabase access token")
    opener = opener if opener is not None else urllib.request.build_opener(NoRedirect())
    deadline = time.monotonic() + 30
    # Any plausible event-local midnight on Monday is later than this.
    floor = dt.datetime.combine(monday - dt.timedelta(days=1), dt.time.min, dt.timezone.utc)
    candidates = []
    for path in ("/events/search", "/events/todos"):
        previous, total = None, None
        seen = set()
        for number in range(1, max_pages + 1):
            timeout = min(8, deadline - time.monotonic())
            if timeout <= 0:
                raise PreviewError("Weekenduo preview timed out")
            # Scheduled search converts an empty string to SQL NULL, which
            # makes its ILIKE match nothing. An explicit wildcard lists all.
            body = {"userId": owner, "page": number, "query": "%" if path == "/events/search" else ""}
            if path == "/events/todos":
                body.update(assigns=[], completed=False)
            request = urllib.request.Request(
                base.rstrip("/") + path,
                data=json.dumps(body).encode(),
                headers={"Content-Type": "application/json", "Authorization": "Bearer " + token},
                method="POST",
            )
            try:
                with opener.open(request, timeout=timeout) as response:
                    data = decode(response.read(MAX_BYTES + 1))
            except urllib.error.HTTPError as error:
                error.close()
                if error.code in (401, 403):
                    raise PreviewError("Weekenduo access token expired or was refused; sign in again") from None
                if 300 <= error.code < 400:
                    raise PreviewError("Weekenduo API redirect refused; check WD_API_URL") from None
                raise PreviewError(f"Weekenduo API returned HTTP {error.code}") from None
            except (OSError, urllib.error.URLError, ValueError):
                raise PreviewError("Could not read the Weekenduo API") from None
            if not isinstance(data, dict):
                raise PreviewError("Invalid Weekenduo response")
            pages, events = data.get("totalPages"), data.get("results")
            if ("totalPages" not in data and number == 1 and data.get("currentPage") == 1
                    and "results" in data and events in ([], None)):
                pages = 0
            if type(pages) is not int:
                raise PreviewError("Invalid Weekenduo response")
            if events is None and pages == 0 and "results" in data:
                events = []
            if (not isinstance(events, list) or not all(isinstance(e, dict) for e in events)
                    or pages < 0 or bool(events) != (number <= pages)
                    or total is not None and pages != total
                    or "currentPage" in data and data["currentPage"] != number):
                raise PreviewError("Invalid Weekenduo response; retry the preview")
            total = pages
            for event in events:
                ident = event_id(event.get("id"))
                if ident in seen:
                    raise PreviewError("Repeated Weekenduo event in paged results; retry the preview")
                seen.add(ident)
            if path == "/events/search":
                for event in events:
                    start = event.get("start")
                    if not start:
                        if previous is not None:
                            raise PreviewError("Unexpected Weekenduo search order")
                        continue
                    at = instant(start)
                    if previous is not None and at > previous:
                        raise PreviewError("Unexpected Weekenduo search order")
                    previous = at
                candidates.extend(event for event in events if event.get("start"))
                if previous is not None and previous < floor:
                    break
            else:
                candidates.extend(events)
            if number >= pages:
                break
        else:
            raise PreviewError("Weekenduo page limit reached; no partial preview shown")
    return select_candidates(candidates, owner, monday, zone)


def snapshot_candidates(doc, owner, monday, zone):
    owner = event_id(owner)
    if (not isinstance(doc, dict) or doc.get("version") != 1 or doc.get("owner") != owner
            or not isinstance(doc.get("events"), list)):
        raise PreviewError("Invalid snapshot or snapshot account does not match WD_USER_ID")
    instant(doc.get("as_of"))
    return {"source": "snapshot", "as_of": doc["as_of"],
            "candidates": select_candidates(doc["events"], owner, monday, zone)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--monday", required=True)
    parser.add_argument("--snapshot")
    args = parser.parse_args()
    try:
        monday = dt.date.fromisoformat(args.monday)
        if monday.weekday() != 0 or monday.isoformat() != args.monday:
            raise PreviewError("Select a Monday in YYYY-MM-DD form")
        owner = event_id(os.environ.get("WD_USER_ID", ""))
        zone = ZoneInfo(os.environ.get("WD_TIMEZONE") or "Europe/Berlin")
        if args.snapshot:
            with open(args.snapshot, "rb") as snapshot:
                result = snapshot_candidates(decode(snapshot.read(MAX_BYTES + 1)), owner, monday, zone)
        else:
            token = sys.stdin.read(16385).rstrip("\n")
            if len(token) > 16384:
                raise PreviewError("Invalid Supabase access token")
            rows = live_candidates(os.environ.get("WD_API_URL", ""), owner, token, monday, zone)
            result = {"source": "live", "as_of": dt.datetime.now(dt.timezone.utc).isoformat(), "candidates": rows}
        print(json.dumps(result, ensure_ascii=True))
    except PreviewError as error:
        print(str(error), file=sys.stderr)
        return 1
    except (ValueError, OSError, OverflowError, ZoneInfoNotFoundError):
        print("Invalid week/timezone or unreadable Weekenduo snapshot", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
