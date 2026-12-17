"""The SQL setup files stay in one clear order and schema.sql stays in sync."""

from database.build_schema import SCHEMA_PATH, build_schema, migration_files


def test_migrations_are_numbered_without_gaps_or_repeats():
    # migration_files() raises if two files share a number or one is missing.
    assert len(migration_files()) >= 1


def test_schema_sql_matches_the_migrations():
    assert SCHEMA_PATH.read_text(encoding="utf-8") == build_schema(), (
        "schema.sql is out of date. Run `python -m database.build_schema` in backend/."
    )


def test_demo_data_is_not_part_of_the_schema():
    assert "DEMO DATA" not in build_schema()


def test_old_names_prototype_is_dropped():
    schema = build_schema()
    assert "create table if not exists public.names" not in schema
    assert "drop table if exists public.names" in schema
