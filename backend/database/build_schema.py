"""Build ``schema.sql``: every migration, in the order it must run, in one file.

The migrations in ``migrations/`` are the source of truth. Each one is safe to
run again, so ``schema.sql`` works both for a new Supabase project and for one
that already has some of the migrations.

Run after adding or changing a migration (CI fails if you forget):

    cd backend
    python -m database.build_schema
"""

import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
MIGRATIONS_DIR = HERE / "migrations"
SCHEMA_PATH = HERE / "schema.sql"

# 001_collections_documents_pages.sql -> number 1
MIGRATION_NAME = re.compile(r"^(\d{3})_[a-z0-9_]+\.sql$")

HEADER = """\
-- ============================================================================
-- Complete database setup for the ASE Manuscript Project.
--
-- GENERATED FILE - do not edit. Change or add a file in migrations/ and run
--     python -m database.build_schema
-- from backend/.
--
-- How to use: open your Supabase project -> SQL Editor -> paste this whole file
-- -> Run. Every step is safe to run again, so it also brings an older database
-- up to date. Demo data is kept apart in seed/ and is not included here.
--
-- Contents, in the order they run:
{contents}
-- ============================================================================
"""


def migration_files() -> list[Path]:
    """The migration files, sorted by number. Raises if the numbering is broken."""
    files = sorted(p for p in MIGRATIONS_DIR.iterdir() if p.suffix == ".sql")
    numbers = []
    for path in files:
        match = MIGRATION_NAME.match(path.name)
        if not match:
            raise ValueError(f"{path.name}: name must look like 001_short_name.sql")
        numbers.append(int(match.group(1)))
    expected = list(range(1, len(files) + 1))
    if numbers != expected:
        raise ValueError(
            f"Migrations must be numbered 001, 002, ... without gaps or repeats; got {numbers}"
        )
    return files


def build_schema() -> str:
    """The text of schema.sql."""
    files = migration_files()
    contents = "\n".join(f"--   {p.name}" for p in files)
    parts = [HEADER.format(contents=contents)]
    for path in files:
        body = path.read_text(encoding="utf-8").strip()
        parts.append(f"\n\n-- >>> migrations/{path.name}\n\n{body}\n")
    return "".join(parts)


def main() -> None:
    SCHEMA_PATH.write_text(build_schema(), encoding="utf-8", newline="\n")
    print(f"Wrote {SCHEMA_PATH.relative_to(HERE.parent)}")


if __name__ == "__main__":
    main()
