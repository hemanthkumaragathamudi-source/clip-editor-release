import pytest
import main


@pytest.fixture(autouse=True)
def _configure_backend_test_defaults():
    """
    Allow Starlette TestClient's default `testserver` Host header and disable
    per-session token enforcement for legacy unit tests unless a test explicitly
    enables authentication via `main.configure_session_token(..., require_auth=True)`.
    """
    prev_allow_testserver = main._allow_testserver_host
    main._allow_testserver_host = True
    main.configure_session_token(None, require_auth=False)
    try:
        yield
    finally:
        main._allow_testserver_host = prev_allow_testserver
        main.configure_session_token(None, require_auth=False)
