"""The made-up archive's works and readers. Everything here was invented for the tests."""

import copy

READERS = {
    # name: password, the pseuds, and each pseud's id
    "quill_tester": {"password": "correct horse 1!", "pseuds": [("quill_tester", 7001)]},
    "two_pens": {"password": "battery staple 2!", "pseuds": [("two_pens", 7002), ("night_pen", 7003)]},
}


def chapter(number, title, paragraphs, words=70):
    """A chapter long enough to fill several screens, whose every paragraph can be told apart."""
    body = []
    for index in range(1, paragraphs + 1):
        sentence = (
            f"Chapter {number}, paragraph {index}: the lamplighter counted the harbour lights again and wrote "
            f"the figure down, because the tide had taken yesterday's page and nobody else kept the tally. "
        )
        body.append("<p>" + (sentence * (1 + words // 35)).strip() + "</p>")
    return {"title": title, "html": "\n".join(body)}


def _work(identifier, title, author, **more):
    work = {
        "id": identifier,
        "title": title,
        "author": author,
        "fandoms": ["Harbour Lights (Invented Series)"],
        "rating": "General Audiences",
        "warnings": ["No Archive Warnings Apply"],
        "categories": ["Gen"],
        "relationships": [],
        "characters": ["Wren Alder", "Captain Osk"],
        "freeforms": ["Lighthouses", "Slow Mornings"],
        "summary": "A made-up summary for a made-up work.",
        "language": "English",
        "published": "2026-11-02",
        "updated": "2026-12-05",
        "complete": True,
        "total": 1,
        "chapters": [chapter(1, "The Tally", 24)],
        "restricted": False,
        "adult": False,
        "moderated": False,
        "guest_kudos": 11,
        "hits": 420,
        "kudos": [],  # reader names
        "comments": [],  # {"id", "author", "pseud", "text", "parent"}
    }
    work.update(more)
    return work


WORKS = [
    _work(
        910001, "The Lamplighter's Tally", "saltmarsh",
        summary="Wren keeps count of the harbour lights. One evening the count is wrong.",
        relationships=["Wren Alder & Captain Osk"],
        chapters=[chapter(1, "The Tally", 26), chapter(2, "The Missing Light", 26), chapter(3, "Low Water", 26)],
        total=3,
    ),
    _work(910002, "Low Tide Ledger", "saltmarsh", freeforms=["Ledgers", "Found Family"]),
    _work(
        910003, "Copper Kettle, Cold Morning", "bramblewick", rating="Teen And Up Audiences",
        complete=False, total=None, chapters=[chapter(1, "Kettle", 22), chapter(2, "Steam", 22)],
        freeforms=["Work In Progress Tag", "Tea"],
    ),
    _work(910004, "Behind the Storm Door", "bramblewick", rating="Explicit", adult=True),
    _work(910005, "Members of the Lamp Guild", "saltmarsh", restricted=True),
    _work(910006, "Letters Held for Review", "bramblewick", moderated=True),
]


def fresh():
    return {
        "readers": copy.deepcopy(READERS),
        "works": {work["id"]: copy.deepcopy(work) for work in WORKS},
        "next_comment": 880001,
    }
