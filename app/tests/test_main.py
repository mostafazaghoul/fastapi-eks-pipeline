"""
Unit tests for the FastAPI to-do application.

Uses FastAPI's TestClient (backed by httpx) so every test runs in-process
without a running server.  The in-memory store is reset before each test
via the module-level fixture so tests are fully isolated from each other.
"""

import importlib

import pytest
from fastapi.testclient import TestClient


# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------


@pytest.fixture(autouse=True)
def reset_store():
    """
    Reset the in-memory store and id counter before every test.

    Importing main and patching its module-level globals is the lightest
    way to get a clean slate without standing up a real database.
    """
    import app.main as main_module

    main_module._store.clear()
    main_module._next_id = 1
    yield


@pytest.fixture()
def client():
    """Return a synchronous TestClient bound to the FastAPI app."""
    from app.main import app

    return TestClient(app)


# ---------------------------------------------------------------------------
# Health endpoint
# ---------------------------------------------------------------------------


def test_health_returns_200(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


# ---------------------------------------------------------------------------
# GET /todos
# ---------------------------------------------------------------------------


def test_list_todos_empty(client):
    response = client.get("/todos")
    assert response.status_code == 200
    assert response.json() == []


def test_list_todos_returns_all_items(client):
    client.post("/todos", json={"title": "Buy milk"})
    client.post("/todos", json={"title": "Walk dog"})
    response = client.get("/todos")
    assert response.status_code == 200
    titles = [item["title"] for item in response.json()]
    assert "Buy milk" in titles
    assert "Walk dog" in titles


# ---------------------------------------------------------------------------
# POST /todos
# ---------------------------------------------------------------------------


def test_create_todo_returns_201(client):
    response = client.post("/todos", json={"title": "Write tests"})
    assert response.status_code == 201


def test_create_todo_response_shape(client):
    response = client.post("/todos", json={"title": "Write tests", "completed": True})
    body = response.json()
    assert body["id"] == 1
    assert body["title"] == "Write tests"
    assert body["completed"] is True


def test_create_todo_default_completed_is_false(client):
    response = client.post("/todos", json={"title": "New task"})
    assert response.json()["completed"] is False


def test_create_multiple_todos_increments_ids(client):
    first = client.post("/todos", json={"title": "First"}).json()
    second = client.post("/todos", json={"title": "Second"}).json()
    assert first["id"] == 1
    assert second["id"] == 2


# ---------------------------------------------------------------------------
# DELETE /todos/{id}
# ---------------------------------------------------------------------------


def test_delete_todo_returns_204(client):
    client.post("/todos", json={"title": "To delete"})
    response = client.delete("/todos/1")
    assert response.status_code == 204


def test_delete_todo_removes_item(client):
    client.post("/todos", json={"title": "Temporary"})
    client.delete("/todos/1")
    todos = client.get("/todos").json()
    assert todos == []


def test_delete_nonexistent_todo_returns_404(client):
    response = client.delete("/todos/999")
    assert response.status_code == 404
    assert "999" in response.json()["detail"]


def test_delete_already_deleted_todo_returns_404(client):
    client.post("/todos", json={"title": "Once"})
    client.delete("/todos/1")
    response = client.delete("/todos/1")
    assert response.status_code == 404
