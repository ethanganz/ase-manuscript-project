"""Private collections are filtered out by the repository query, not only by the route."""

from uuid import uuid4

import pytest

from database.repository import InMemoryRepository, SupabaseRepository


@pytest.fixture
def repo_with_collections():
    repo = InMemoryRepository()
    ada, bob = str(uuid4()), str(uuid4())
    repo.create_collection("Ada public", None, ada, is_public=True)
    repo.create_collection("Ada private", None, ada, is_public=False)
    repo.create_collection("Bob private", None, bob, is_public=False)
    return repo, ada, bob


def _names(rows):
    return sorted(r["name"] for r in rows)


def test_visitors_only_get_public_collections(repo_with_collections):
    repo, _, _ = repo_with_collections
    assert _names(repo.list_visible_collections(None)) == ["Ada public"]


def test_users_get_public_plus_their_own_private_collections(repo_with_collections):
    repo, ada, bob = repo_with_collections
    assert _names(repo.list_visible_collections(ada)) == ["Ada private", "Ada public"]
    assert _names(repo.list_visible_collections(bob)) == ["Ada public", "Bob private"]


def test_owned_collections(repo_with_collections):
    repo, ada, bob = repo_with_collections
    assert _names(repo.list_owned_collections(ada)) == ["Ada private", "Ada public"]
    assert _names(repo.list_owned_collections(bob)) == ["Bob private"]


class RecordingQuery:
    """Stands in for the Supabase query builder and remembers the filters."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def method(*args, **kwargs):
            self.calls.append((name, args))
            return self

        return method

    def execute(self):
        return type("Result", (), {"data": []})()


def _supabase_repo(query):
    repo = SupabaseRepository.__new__(SupabaseRepository)  # skip the real client
    repo._t = lambda table: query
    return repo


def test_supabase_query_filters_visibility_for_visitors():
    query = RecordingQuery()
    _supabase_repo(query).list_visible_collections(None)
    assert ("eq", ("is_public", True)) in query.calls


def test_supabase_query_filters_visibility_for_users():
    query = RecordingQuery()
    user_id = str(uuid4())
    _supabase_repo(query).list_visible_collections(user_id)
    assert ("or_", (f"is_public.eq.true,owner_id.eq.{user_id}",)) in query.calls


def test_supabase_query_rejects_a_non_uuid_viewer():
    with pytest.raises(ValueError):
        _supabase_repo(RecordingQuery()).list_visible_collections("x,is_public.eq.false")
