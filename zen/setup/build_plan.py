#!/usr/bin/env python3
"""Seed plan.json for the Zen setup add-on from Arc's data.

Arc's files are only read. The plan file is the single place that holds
personal values: you fill in its hand-written keys (see plan.example.json),
this script fills in the keys listed in SEEDED from Arc, and the add-on reads
the result. Every other key is written back as it was, which matters for the
ones that describe Zen rather than Arc: remove_essentials, delete_containers
and shortcuts.

    uv run --no-project python build_plan.py [--plan PATH] [--addon-dir DIR]
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

HERE = Path(__file__).resolve().parent
SCHEMA_VERSION = 1
SEEDED = "spaces[].essentials, spaces[].pins, search_engines"
ARC_DIR = "~/Library/Application Support/Arc"
ARC_DEFAULTS = {
    "sidebar": f"{ARC_DIR}/StorableSidebar.json",
    "web_data": f"{ARC_DIR}/User Data/Default/Web Data",
    "search_alias_prefix": "@",
    "search_alias_skip": [],
}
# Keys of an older plan layout. They are no longer read by the add-on.
LEGACY_KEYS = {
    "remove_essentials_hosts": "remove_essentials",
    "reset_shortcuts": "shortcuts",
}
# Placeholders Firefox's search service substitutes (SearchEngine.sys.mjs).
FIREFOX_PARAMS = {"searchTerms", "inputEncoding"}


def warn(message: str) -> None:
    print(f"warning: {message}", file=sys.stderr)


def fail(message: str) -> None:
    sys.exit(f"error: {message}")


# --- Arc sidebar -----------------------------------------------------------


def load_sidebar(path: Path) -> dict:
    """Return the sidebar container that holds items, spaces and favorites."""
    data = json.loads(path.read_text(encoding="utf-8"))
    for container in data["sidebar"]["containers"]:
        if "items" in container and "spaces" in container:
            return container
    fail(f"no container with items and spaces in {path}")


def profile_name(marker: dict) -> str:
    """Arc marks a profile as {"default": true} or by its Chromium directory."""
    if marker.get("default"):
        return "Default"
    return marker.get("custom", {}).get("_0", {}).get("directoryBasename", "")


def as_tab(item: dict) -> dict | None:
    tab = item["data"]["tab"]
    url = tab.get("savedURL") or ""
    if urlsplit(url).scheme not in ("http", "https"):
        warn(f"skipping tab without an http(s) URL: {url!r}")
        return None
    return {"title": item.get("title") or tab.get("savedTitle") or url, "url": url}


def tabs_under(items: dict, parent_id: str, into_folders: bool) -> list[dict]:
    """Tabs below a container, in sidebar order. Split views are flattened.

    Folders are skipped unless into_folders is set, in which case their tabs
    are flattened into the same list.
    """
    tabs: list[dict] = []
    for child_id in items.get(parent_id, {}).get("childrenIds", []):
        child = items.get(child_id)
        if not child:
            continue
        data = child.get("data", {})
        if "tab" in data:
            tab = as_tab(child)
            if tab:
                tabs.append(tab)
        elif "splitView" in data or (into_folders and "list" in data):
            tabs.extend(tabs_under(items, child_id, into_folders))
    seen: set[str] = set()
    return [t for t in tabs if not (t["url"] in seen or seen.add(t["url"]))]


def seed_spaces(plan: dict, sidebar: dict) -> None:
    items = {x["id"]: x for x in sidebar["items"] if isinstance(x, dict)}
    arc_spaces = {s.get("title"): s for s in sidebar["spaces"] if isinstance(s, dict)}
    # Flat [marker, container id, marker, container id, ...].
    top_apps = sidebar.get("topAppsContainerIDs", [])
    favorites = {
        profile_name(marker): container_id
        for marker, container_id in zip(top_apps[::2], top_apps[1::2])
        if isinstance(marker, dict)
    }
    for space in plan["spaces"]:
        arc = space.get("arc")
        if not arc:
            continue
        # A title edited by hand in the plan survives a re-seed of the same URL.
        titles = {
            t["url"]: t["title"]
            for key in ("essentials", "pins")
            for t in space.get(key, [])
        }
        profile = arc.get("profile", "Default")
        if profile in favorites:
            space["essentials"] = tabs_under(items, favorites[profile], True)
        else:
            warn(f'Arc has no favorites for profile "{profile}"')
            space["essentials"] = []
        arc_space = arc_spaces.get(arc.get("space"))
        if not arc_space:
            fail(
                f'Arc has no space titled "{arc.get("space")}" (found: {sorted(t for t in arc_spaces if t)})'
            )
        if profile_name(arc_space.get("profile", {})) != profile:
            warn(f'Arc space "{arc["space"]}" is not on profile "{profile}"')
        # Flat ["unpinned", id, "pinned", id].
        ids = arc_space.get("containerIDs", [])
        pinned = dict(zip(ids[::2], ids[1::2])).get("pinned")
        mode = arc.get("pins", "loose")
        if mode not in ("loose", "all", "none"):
            fail(f'spaces[].arc.pins must be "loose", "all" or "none", got {mode!r}')
        space["pins"] = (
            [] if mode == "none" else tabs_under(items, pinned, mode == "all")
        )
        for tab in space["essentials"] + space["pins"]:
            tab["title"] = titles.get(tab["url"], tab["title"])


# --- Arc site searches -----------------------------------------------------


def firefox_template(url: str) -> tuple[str | None, str]:
    """Turn a Chromium search template into one Firefox accepts.

    Firefox reads {searchTerms} as is, in the query, the path or the fragment.
    Chromium's {google:...} placeholders have no Firefox counterpart.
    """
    url = url.replace("{google:baseURL}", "https://www.google.com/")
    url = re.sub(r"\{google:[^}]*\}", "", url)
    if urlsplit(url).scheme not in ("http", "https"):
        return None, "not an http(s) URL"
    if "{searchTerms}" not in url:
        return None, "no {searchTerms}"
    unknown = set(re.findall(r"\{(\w+)\??\}", url)) - FIREFOX_PARAMS
    if unknown:
        return None, f"placeholders Firefox does not know: {sorted(unknown)}"
    return url, ""


def seed_search_engines(
    plan: dict, web_data: Path, prefix: str, skip: list[str]
) -> None:
    engines = []
    with tempfile.TemporaryDirectory() as tmp:
        # Arc may hold the database open: work on a copy, never the original.
        copy = Path(tmp) / "web_data.sqlite"
        shutil.copy2(web_data, copy)
        journal = web_data.with_name(web_data.name + "-journal")
        if journal.exists():
            shutil.copy2(journal, copy.with_name(copy.name + "-journal"))
        db = sqlite3.connect(copy)
        try:
            columns = {row[1] for row in db.execute("PRAGMA table_info(keywords)")}
            # is_active: 0 unspecified, 1 active, 2 turned off.
            active = "AND is_active != 2" if "is_active" in columns else ""
            rows = db.execute(
                f"SELECT short_name, keyword, url FROM keywords WHERE keyword LIKE ? {active} ORDER BY id",
                (prefix.replace("%", "") + "%",),
            ).fetchall()
        finally:
            db.close()
    for name, alias, url in rows:
        if not alias.startswith(prefix) or alias in skip:
            continue
        template, why = firefox_template(url)
        if template is None:
            warn(f"skipping search {alias}: {why}")
            continue
        engines.append({"name": name, "alias": alias, "url": template})
    plan["search_engines"] = engines


# --- Plan file -------------------------------------------------------------


def load_plan(path: Path) -> dict:
    if not path.exists():
        fail(
            f"no plan at {path}.\n"
            f"Copy {HERE / 'plan.example.json'} there, edit the hand-written keys, then rerun."
        )
    try:
        plan = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        fail(f"{path} is not valid JSON: {e}")
    if plan.get("schema_version") != SCHEMA_VERSION:
        fail(f"{path}: schema_version must be {SCHEMA_VERSION}")
    spaces = plan.get("spaces")
    if not isinstance(spaces, list) or not spaces:
        fail(f"{path}: spaces must be a non-empty list")
    names = [space.get("name") for space in spaces]
    if not all(isinstance(name, str) and name for name in names) or len(
        set(names)
    ) != len(names):
        fail(f"{path}: every space needs a unique name, got {names}")
    for old, new in LEGACY_KEYS.items():
        if old in plan:
            fail(f"{path}: {old} is no longer read, use {new} (see plan.example.json)")
    return plan


def hand_written(plan: dict) -> str:
    """Everything seeding must leave alone, as comparable text."""
    kept = {
        key: value
        for key, value in plan.items()
        if key not in ("spaces", "search_engines", "seeded")
    }
    kept["spaces"] = [
        {
            key: value
            for key, value in space.items()
            if key not in ("essentials", "pins")
        }
        for space in plan["spaces"]
    ]
    return json.dumps(kept, sort_keys=True)


def write_json(path: Path, plan: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(
        json.dumps(plan, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    os.replace(tmp, path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument(
        "--plan",
        type=Path,
        default=Path(os.environ.get("ZEN_SETUP_PLAN") or HERE / "plan.json"),
        help="plan file to read and update in place (env ZEN_SETUP_PLAN, default: next to this script)",
    )
    parser.add_argument(
        "--addon-dir",
        type=Path,
        default=Path(os.environ.get("ZEN_SETUP_ADDON_DIR") or HERE / "addon"),
        help="add-on folder that gets a copy of the plan (env ZEN_SETUP_ADDON_DIR)",
    )
    parser.add_argument(
        "--no-addon-copy",
        action="store_true",
        help="do not copy the plan into the add-on folder",
    )
    parser.add_argument(
        "--no-seed",
        action="store_true",
        help="keep the plan as it is, only copy it into the add-on",
    )
    args = parser.parse_args()

    plan_path = args.plan.expanduser()
    plan = load_plan(plan_path)
    if not args.no_seed:
        arc = {**ARC_DEFAULTS, **plan.get("arc", {})}
        sidebar_path = Path(arc["sidebar"]).expanduser()
        web_data_path = Path(arc["web_data"]).expanduser()
        for source in (sidebar_path, web_data_path):
            if not source.exists():
                fail(f"Arc file not found: {source}")
        untouched = hand_written(plan)
        seed_spaces(plan, load_sidebar(sidebar_path))
        seed_search_engines(
            plan, web_data_path, arc["search_alias_prefix"], arc["search_alias_skip"]
        )
        if hand_written(plan) != untouched:
            fail("seeding changed a hand-written key; nothing was written")
        plan["seeded"] = {
            "at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "by": "build_plan.py",
            "keys": SEEDED,
        }
        write_json(plan_path, plan)
        print(f"wrote {plan_path}")
    if not args.no_addon_copy:
        addon_plan = args.addon_dir.expanduser() / "plan.json"
        write_json(addon_plan, plan)
        print(f"wrote {addon_plan}")

    for space in plan["spaces"]:
        container = (
            f'container "{space["container"]}"'
            if space.get("container")
            else "no container"
        )
        essentials, pins = space.get("essentials", []), space.get("pins", [])
        print(
            f'space "{space["name"]}" ({container}): {len(essentials)} essentials, {len(pins)} pins'
        )
    engines = plan.get("search_engines", [])
    print(f"search engines: {len(engines)} ({' '.join(e['alias'] for e in engines)})")


if __name__ == "__main__":
    try:
        main()
    except (
        OSError,
        ValueError,
        KeyError,
        TypeError,
        AttributeError,
        sqlite3.Error,
    ) as e:
        # Bad input (a hand-edited plan, a new Arc format) ends in one line, not a traceback.
        fail(f"{type(e).__name__}: {e}")
