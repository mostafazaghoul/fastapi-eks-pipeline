"""
FastAPI to-do list application.

Exposes three endpoints:
  GET  /health          — liveness check
  GET  /todos           — list all to-do items
  POST /todos           — create a to-do item
  DELETE /todos/{id}    — delete a to-do item by id
"""

from __future__ import annotations

from typing import Dict, List

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI(title="ToDo API", version="1.0.0")

# In-memory store: maps item id → item dict.
_store: Dict[int, dict] = {}
_next_id: int = 1


# ---------------------------------------------------------------------------
# Schemas
# ---------------------------------------------------------------------------


class TodoCreate(BaseModel):
    title: str
    completed: bool = False


class TodoItem(BaseModel):
    id: int
    title: str
    completed: bool


# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------


@app.get("/health", tags=["health"])
def health() -> dict:
    """Return a simple alive response used by Kubernetes probes."""
    return {"status": "ok"}


@app.get("/todos", response_model=List[TodoItem], tags=["todos"])
def list_todos() -> List[TodoItem]:
    """Return every to-do item currently in the store."""
    return [TodoItem(**item) for item in _store.values()]


@app.post("/todos", response_model=TodoItem, status_code=201, tags=["todos"])
def create_todo(payload: TodoCreate) -> TodoItem:
    """Create a new to-do item and return it with its assigned id."""
    global _next_id
    item = {"id": _next_id, "title": payload.title, "completed": payload.completed}
    _store[_next_id] = item
    _next_id += 1
    return TodoItem(**item)


@app.delete("/todos/{todo_id}", status_code=204, tags=["todos"])
def delete_todo(todo_id: int) -> None:
    """Delete the to-do item with the given id, or raise 404 if not found."""
    if todo_id not in _store:
        raise HTTPException(status_code=404, detail=f"Todo {todo_id} not found")
    del _store[todo_id]
