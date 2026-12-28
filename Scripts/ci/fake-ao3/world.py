"""The made-up archive's works and readers. Everything here was invented for the tests."""

import copy
import re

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
        "comments": [],  # {"id", "author", "pseud", "text", "parent", "at"}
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
    _work(910008, "Uncharted Shoal", "tideglass", rating="Not Rated",
          fandoms=["Tideglass Charts (Invented Series)"], characters=["Ines Marrow"]),
    _work(910009, "Two Nights in the Cellar", "undertow", rating="Explicit", adult=True, total=2,
          fandoms=["Undertow Letters (Invented Series)"], characters=["Ada Fenn"],
          chapters=[chapter(1, "The First", 8), chapter(2, "The Second", 8)]),
]


RATINGS = {"9": "Not Rated", "10": "General Audiences", "11": "Teen And Up Audiences", "12": "Mature", "13": "Explicit"}


def _words(work):
    return len(re.sub(r"<[^>]+>", " ", " ".join(chapter["html"] for chapter in work["chapters"])).split())


def _text(work):
    return " ".join([work["title"], work["author"], work["summary"], *work["fandoms"], *work["relationships"],
                     *work["characters"], *work["freeforms"]]).lower()


def _names(value):
    return [name.strip().lower() for name in value.split(",") if name.strip()]


def _has(kind):
    return lambda work, value: set(_names(value)) <= {tag.lower() for tag in work[kind]}


def _excludes(work, value):
    tags = {t.lower() for kind in ("fandoms", "relationships", "characters", "freeforms") for t in work[kind]}
    return not tags & set(_names(value))


def _range(count):
    def holds(work, value):
        match = re.fullmatch(r"> ?(\d+)|< ?(\d+)|(\d+)-(\d+)", value)
        if match is None:
            return False
        more, less, start, end = (int(g) if g else None for g in match.groups())
        number = count(work)
        if more is not None:
            return number > more
        return number < less if less is not None else start <= number <= end
    return holds


def _clauses(value):
    """AO3's query language as far as the app writes it: words, field:value, -field:value and (one OR another)."""
    return [clause.strip("()").split(" OR ") for clause in re.findall(r"\([^()]*\)|\S+", value) if clause != "AND"]


def _term(work, term):
    match = re.fullmatch(r"(-?)(id|rating_ids|revised_at):(.+)", term)
    if match is None:
        return all(word in _text(work) for word in re.findall(r"[\w'-]+", term.lower()))
    without, field, wanted = match.groups()
    if field == "revised_at":
        return wanted.startswith(">=") and work["updated"] >= wanted[2:]
    has = str(work["id"]) == wanted if field == "id" else work["rating"] == RATINGS.get(wanted)
    return has != bool(without)


def _query(work, value):
    return all(any(_term(work, term) for term in clause) for clause in _clauses(value))


def unknown_syntax(value):
    """The parts of a query that this archive would only be guessing at."""
    return [term for clause in _clauses(value) for term in clause
            if re.match(r'-|"|\w+:', term) and not re.fullmatch(r"-?(id|rating_ids):\d+|revised_at:>=[\d-]+", term)]


# The fields of AO3's search form that this archive answers, as (work, what was asked) -> does it match.
SEARCH_FIELDS = {
    "query": _query,
    "title": lambda work, value: value.lower() in work["title"].lower(),
    "creators": lambda work, value: value.lower() in work["author"].lower(),
    "fandom_names": _has("fandoms"),
    "character_names": _has("characters"),
    "relationship_names": _has("relationships"),
    "freeform_names": _has("freeforms"),
    "excluded_tag_names": _excludes,
    "rating_ids": lambda work, value: work["rating"] == RATINGS.get(value),
    "complete": lambda work, value: work["complete"] == (value == "T"),
    "single_chapter": lambda work, value: value != "1" or work["total"] == 1,
    "word_count": _range(_words),
    "hits": _range(lambda work: work["hits"]),
    "kudos_count": _range(lambda work: work["guest_kudos"] + len(work["kudos"])),
}

SORTS = {
    "revised_at": lambda work: work["updated"],
    "title_to_sort_on": lambda work: work["title"].lower(),
    "authors_to_sort_on": lambda work: work["author"].lower(),
    "word_count": _words,
    "hits": lambda work: work["hits"],
}


def fresh():
    return {
        "readers": copy.deepcopy(READERS),
        "works": {work["id"]: copy.deepcopy(work) for work in WORKS},
        "next_comment": 880001,
    }
