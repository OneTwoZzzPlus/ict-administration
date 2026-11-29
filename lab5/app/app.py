#!/usr/bin/env python3

import os
import sqlite3
from contextlib import asynccontextmanager, contextmanager
from pathlib import Path
from typing import Literal

from fastapi import FastAPI, HTTPException, Response
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

DB_PATH = os.getenv("DB_PATH", "pets.db")

Species = Literal["dog", "cat", "bird", "fish", "rabbit", "hamster"]


class PetIn(BaseModel):
    name: str = Field(min_length=1, max_length=40)
    species: Species
    age: int = Field(ge=0, le=100)
    owner: str = Field(default="", max_length=60)
    note: str = Field(default="", max_length=200)


class Pet(PetIn):
    id: int


SEED = (
    PetIn(name="Барсик", species="cat", age=4, owner="Анна", note="Спит на клавиатуре"),
    PetIn(name="Рекс", species="dog", age=2, owner="Игорь", note="Обожает мячик"),
    PetIn(name="Кеша", species="bird", age=1, owner="Мария", note="Повторяет «привет»"),
)

COLUMNS = "name, species, age, owner, note"


@contextmanager
def db():
    """Соединение на один запрос: commit при успехе, rollback при ошибке."""
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    try:
        with conn:
            yield conn
    finally:
        conn.close()


def init_db(seed: bool = True) -> None:
    with db() as conn:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS pets (
                id      INTEGER PRIMARY KEY AUTOINCREMENT,
                name    TEXT    NOT NULL,
                species TEXT    NOT NULL,
                age     INTEGER NOT NULL,
                owner   TEXT    NOT NULL DEFAULT '',
                note    TEXT    NOT NULL DEFAULT ''
            )
            """
        )
        # Стартовые питомцы добавляются только при самом первом создании БД
        first_run = conn.execute("PRAGMA user_version").fetchone()[0] == 0
        if first_run:
            if seed:
                conn.executemany(
                    f"INSERT INTO pets ({COLUMNS}) VALUES (?, ?, ?, ?, ?)",
                    [tuple(p.model_dump().values()) for p in SEED],
                )
            conn.execute("PRAGMA user_version = 1")


@asynccontextmanager
async def lifespan(_: FastAPI):
    init_db()
    yield


app = FastAPI(title="Pets", lifespan=lifespan)


def _values(data: PetIn) -> tuple:
    return (data.name, data.species, data.age, data.owner, data.note)


@app.get("/ping")
def ping():
    return {"status": "ok"}


@app.get("/api/pets", response_model=list[Pet])
def list_pets():
    with db() as conn:
        rows = conn.execute("SELECT * FROM pets ORDER BY id").fetchall()
    return [dict(r) for r in rows]


@app.post("/api/pets", response_model=Pet, status_code=201)
def create_pet(data: PetIn):
    with db() as conn:
        cur = conn.execute(
            f"INSERT INTO pets ({COLUMNS}) VALUES (?, ?, ?, ?, ?)", _values(data)
        )
        pet_id = cur.lastrowid
    return Pet(id=pet_id, **data.model_dump())


@app.get("/api/pets/{pet_id}", response_model=Pet)
def get_pet(pet_id: int):
    with db() as conn:
        row = conn.execute("SELECT * FROM pets WHERE id = ?", (pet_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "Питомец не найден")
    return dict(row)


@app.put("/api/pets/{pet_id}", response_model=Pet)
def update_pet(pet_id: int, data: PetIn):
    with db() as conn:
        cur = conn.execute(
            "UPDATE pets SET name=?, species=?, age=?, owner=?, note=? WHERE id=?",
            (*_values(data), pet_id),
        )
    if cur.rowcount == 0:
        raise HTTPException(404, "Питомец не найден")
    return Pet(id=pet_id, **data.model_dump())


@app.delete("/api/pets/{pet_id}", status_code=204)
def delete_pet(pet_id: int):
    with db() as conn:
        cur = conn.execute("DELETE FROM pets WHERE id = ?", (pet_id,))
    if cur.rowcount == 0:
        raise HTTPException(404, "Питомец не найден")
    return Response(status_code=204)


@app.get("/", include_in_schema=False)
def index():
    return FileResponse(Path(__file__).parent / "index.html")