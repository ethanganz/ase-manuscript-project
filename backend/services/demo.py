"""Demo mode: run the whole app locally without a Supabase project.

Turned on with ``DEMO_MODE=true`` in backend/.env. Everything is kept in memory
(the same fakes the tests use), so it is gone when the server stops.

The app starts with one verified account and one public collection that already
has a transcribed page and places on the map:

    email:    demo@example.com
    password: demo-password

Verification emails for new accounts are not sent; the link is printed in the
server log instead, so registering also works offline.
"""

import io
import logging
from functools import lru_cache

from PIL import Image, ImageDraw

from database.repository import InMemoryRepository
from services.auth import hash_password
from services.email import EmailSender
from services.ingest import ingest_upload
from services.storage import InMemoryStorage

logger = logging.getLogger("uvicorn.error")

DEMO_EMAIL = "demo@example.com"
DEMO_PASSWORD = "demo-password"

# A short, made-up letter. Each place carries the same fields the HTR-NLP
# pipeline produces, so the viewer and the map behave as with real data.
_ZURICH = {
    "official_place_id": "l587",
    "name": "Zürich",
    "country_code": "CH",
    "lat": 47.3769,
    "lng": 8.5417,
}
_BASEL = {
    "official_place_id": "demo-basel",
    "name": "Basel",
    "country_code": "CH",
    "lat": 47.5596,
    "lng": 7.5886,
}
_STRASBOURG = {
    "official_place_id": "demo-strasbourg",
    "name": "Strasbourg",
    "country_code": "FR",
    "lat": 48.5734,
    "lng": 7.7521,
}
DEMO_LINES = [
    ("S. Gratiam et pacem a Domino.", None),
    ("Literas tuas ex Basilea accepi,", ("Basilea", _BASEL)),
    ("quas Argentinae scripsisti.", ("Argentinae", _STRASBOURG)),
    ("Valde gaudeo te salvum esse.", None),
    ("Tiguri, 3. Martii 1549.", ("Tiguri", _ZURICH)),
]


class ConsoleEmailSender(EmailSender):
    """Writes emails to the server log instead of sending them."""

    def __init__(self) -> None:
        self.outbox: list[dict] = []

    def send(self, to, subject, html_body, text_body):
        self.outbox.append({"to": to, "subject": subject, "html": html_body, "text": text_body})
        logger.warning("DEMO_MODE: email to %s (not sent)\n%s", to, text_body)


def _page_image(width: int = 1000, height: int = 700) -> tuple[bytes, list[list[int]]]:
    """A plain 'letter' image with the demo lines, plus each line's box."""
    image = Image.new("RGB", (width, height), (246, 240, 224))
    draw = ImageDraw.Draw(image)
    boxes = []
    for index, (text, _) in enumerate(DEMO_LINES):
        top = 80 + index * 110
        draw.text((80, top), text, fill=(60, 45, 30), font_size=40)
        boxes.append([70, top - 10, width - 70, top + 60])
    buffer = io.BytesIO()
    image.save(buffer, "PNG")
    return buffer.getvalue(), boxes


def _line_rows(boxes: list[list[int]]) -> list[dict]:
    rows = []
    for index, ((text, place), bbox) in enumerate(zip(DEMO_LINES, boxes)):
        places = []
        if place:
            word, info = place
            start = text.index(word)
            places.append(
                {
                    "start": start,
                    "end": start + len(word),
                    "text": word,
                    "place_link_status": "resolved",
                    "official_place_candidates": [
                        {
                            "official_place_id": info["official_place_id"],
                            "canonical_name": info["name"],
                            "country_code": info["country_code"],
                            "latitude": info["lat"],
                            "longitude": info["lng"],
                        }
                    ],
                }
            )
        rows.append({"line_index": index, "text": text, "bbox": bbox, "places": places})
    return rows


def seed(repo: InMemoryRepository, storage: InMemoryStorage) -> None:
    """Add the demo account and a public collection with one transcribed page."""
    user = repo.create_user(DEMO_EMAIL, hash_password(DEMO_PASSWORD), "Demo", "User")
    repo.mark_email_verified(user["id"])
    collection = repo.create_collection(
        "Demo letters",
        "Sample data for local development (DEMO_MODE). Lost when the server stops.",
        user["id"],
        is_public=True,
    )

    image, boxes = _page_image()
    [outcome] = ingest_upload(repo, storage, collection["id"], "demo_letter.png", io.BytesIO(image))
    if not outcome.accepted:
        raise RuntimeError(f"Demo page was rejected: {outcome.error}")
    [page] = repo.list_pages(outcome.document_id)

    lines = _line_rows(boxes)
    repo.save_page_lines(page["id"], lines, page["width"], page["height"])
    repo.replace_page_mentions(
        page["id"],
        [{**info, "snippet": text} for text, place in DEMO_LINES if place for info in [place[1]]],
    )


@lru_cache(maxsize=1)
def demo_backends() -> tuple[InMemoryRepository, InMemoryStorage, ConsoleEmailSender]:
    """The one in-memory database, storage and mailer shared by every request."""
    repo, storage = InMemoryRepository(), InMemoryStorage()
    seed(repo, storage)
    logger.warning(
        "DEMO_MODE is on: data is kept in memory only. Log in with %s / %s",
        DEMO_EMAIL,
        DEMO_PASSWORD,
    )
    return repo, storage, ConsoleEmailSender()
