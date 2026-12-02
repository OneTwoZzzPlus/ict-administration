#!/usr/bin/env python3

import app as app_module
import pytest
from fastapi.testclient import TestClient

client = TestClient(app_module.app)

PET = {"name": "Мурка", "species": "cat", "age": 3, "owner": "Олег", "note": "тест"}


@pytest.fixture(autouse=True)
def clean_state(tmp_path, monkeypatch):
    """Каждый тест работает с новой пустой БД во временной папке."""
    monkeypatch.setattr(app_module, "DB_PATH", str(tmp_path / "test.db"))
    app_module.init_db(seed=False)
    yield


def test_ping():
    r = client.get("/ping")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_index_page():
    r = client.get("/")
    assert r.status_code == 200
    assert "text/html" in r.headers["content-type"]


def test_list_empty():
    assert client.get("/api/pets").json() == []


def test_create_and_get():
    r = client.post("/api/pets", json=PET)
    assert r.status_code == 201
    created = r.json()
    assert created["id"] == 1
    assert created["name"] == PET["name"]

    r = client.get(f"/api/pets/{created['id']}")
    assert r.status_code == 200
    assert r.json() == created


def test_list_after_create():
    client.post("/api/pets", json=PET)
    client.post("/api/pets", json={**PET, "name": "Рекс", "species": "dog"})
    names = [p["name"] for p in client.get("/api/pets").json()]
    assert names == ["Мурка", "Рекс"]


def test_update():
    pet_id = client.post("/api/pets", json=PET).json()["id"]
    r = client.put(f"/api/pets/{pet_id}", json={**PET, "name": "Новая", "age": 5})
    assert r.status_code == 200
    assert r.json()["name"] == "Новая"
    assert r.json()["age"] == 5
    assert client.get(f"/api/pets/{pet_id}").json()["name"] == "Новая"


def test_delete():
    pet_id = client.post("/api/pets", json=PET).json()["id"]
    assert client.delete(f"/api/pets/{pet_id}").status_code == 204
    assert client.get(f"/api/pets/{pet_id}").status_code == 404


def test_not_found():
    assert client.get("/api/pets/999").status_code == 404
    assert client.put("/api/pets/999", json=PET).status_code == 404
    assert client.delete("/api/pets/999").status_code == 404


@pytest.mark.parametrize(
    "bad",
    [
        {**PET, "name": ""},           # пустое имя
        {**PET, "species": "dragon"},  # неизвестный вид
        {**PET, "age": -1},            # отрицательный возраст
        {**PET, "age": "много"},       # не число
        {"species": "cat", "age": 1},  # нет имени
    ],
)
def test_validation_errors(bad):
    assert client.post("/api/pets", json=bad).status_code == 422


def test_data_persists_between_connections():
    """Данные лежат в файле, а не в памяти процесса."""
    pet_id = client.post("/api/pets", json=PET).json()["id"]
    import sqlite3

    with sqlite3.connect(app_module.DB_PATH) as conn:
        row = conn.execute("SELECT name FROM pets WHERE id = ?", (pet_id,)).fetchone()
    assert row[0] == PET["name"]