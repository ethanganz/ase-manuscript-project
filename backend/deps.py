from fastapi import Depends, HTTPException
from fastapi.security import APIKeyCookie

import config
from database.repository import Repository, SupabaseRepository
from services.auth import decode_token
from services.email import EmailSender, ResendEmailSender
from services.llm import LLM, LLMUnavailable, llm_for
from services.storage import ObjectStorage, SupabaseStorage

# Reads the login cookie. Also shows the lock icon in the API docs.
auth_cookie = APIKeyCookie(name=config.AUTH_COOKIE_NAME, auto_error=False)


def _demo():
    """The shared in-memory backends of demo mode (see services/demo.py)."""
    from services.demo import demo_backends

    return demo_backends()


def get_repo() -> Repository:
    """FastAPI dependency. Tests override this with an in-memory repository."""
    return _demo()[0] if config.DEMO_MODE else SupabaseRepository()


def get_storage() -> ObjectStorage:
    """FastAPI dependency. Tests override this with in-memory storage."""
    return _demo()[1] if config.DEMO_MODE else SupabaseStorage()


def get_mailer() -> EmailSender:
    """FastAPI dependency. Tests override this with an in-memory outbox."""
    return _demo()[2] if config.DEMO_MODE else ResendEmailSender()


def get_optional_user(
    token: str | None = Depends(auth_cookie),
    repo: Repository = Depends(get_repo),
) -> dict | None:
    """FastAPI dependency. Returns the logged-in user, or None for visitors."""
    user_id = decode_token(token) if token else None
    return repo.get_user(user_id) if user_id else None


def get_current_user(user: dict | None = Depends(get_optional_user)) -> dict:
    """FastAPI dependency. Returns the logged-in user or answers 401."""
    if user is None:
        raise HTTPException(status_code=401, detail="Not authenticated")
    return user


def can_view(collection: dict, user: dict | None) -> bool:
    """Public collections are for everyone; private ones only for their owner."""
    if collection.get("is_public", True):
        return True
    return user is not None and collection.get("owner_id") == user["id"]


def require_visible_collection(repo: Repository, collection_id: str, user: dict | None) -> dict:
    """Return the collection, or answer 404 if it is missing or private to someone else.

    404 (not 403) so visitors cannot tell that a private collection exists.
    """
    collection = repo.get_collection(collection_id) if collection_id else None
    if collection is None or not can_view(collection, user):
        raise HTTPException(status_code=404, detail="Collection not found")
    return collection


def get_llm_chooser():
    """FastAPI dependency: a function that returns the model for a provider name.

    Tests override this with ``lambda: (lambda provider: fake)``.
    """
    return llm_for


def get_llm() -> LLM:
    """FastAPI dependency. Tests override this with a fake model."""
    try:
        return llm_for(None)
    except LLMUnavailable as error:  # not configured
        raise HTTPException(
            status_code=503, detail={"code": "llm_unavailable", "message": str(error)}
        )
