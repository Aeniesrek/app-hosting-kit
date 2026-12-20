"""テンプレートのサンプルアプリ：ひとこと掲示板。

自分のアプリに置き換える場合も、次の要件（約束事 5章）を満たすこと。
  - GET /health はデータストアに依存せず 200 を返す
  - データストアは hosting_kit.storage（ストレージアダプター）経由でのみ使う。boto3 などを直接呼ばない
  - ログは標準出力に出す。永続化が必要なデータはデータストアに置く（実行環境は毎晩削除される）
"""

from __future__ import annotations

import logging
import os
import uuid
from datetime import UTC, datetime
from functools import lru_cache
from pathlib import Path
from typing import Annotated

from fastapi import Depends, FastAPI
from fastapi.responses import FileResponse
from hosting_kit.storage import Store, get_store
from pydantic import BaseModel, Field, field_validator

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"))
log = logging.getLogger("app")

APP_NAME = os.getenv("APP_NAME", "local")
APP_VERSION = os.getenv("APP_VERSION", "local")
STATIC = Path(__file__).parent / "static"
PARTITION = "NOTE"  # 掲示板の書き込みはすべてこのパーティションキーに格納する

app = FastAPI(title=APP_NAME)


@lru_cache(maxsize=1)
def _store() -> Store:
    return get_store()


def store_dep() -> Store:
    return _store()


StoreDep = Annotated[Store, Depends(store_dep)]


class NoteRequest(BaseModel):
    text: str = Field(min_length=1, max_length=140)

    @field_validator("text")
    @classmethod
    def _strip(cls, v: str) -> str:
        v = v.strip()
        if not v:
            raise ValueError("空の書き込みはできません")
        return v


@app.get("/")
def index() -> FileResponse:
    return FileResponse(STATIC / "index.html")


@app.get("/health")
def health() -> dict:
    # データストアには接続しない（データストアの障害でタスクが異常と判定され再起動されるのを防ぐ）
    return {"status": "ok", "app": APP_NAME, "version": APP_VERSION}


@app.get("/api/notes")
def list_notes(store: StoreDep, limit: int = 20) -> list[dict]:
    limit = max(1, min(limit, 100))
    # sk は「作成日時#id」のため、降順で取得すると新しい順になる
    return [{"id": r.data["id"], "text": r.data["text"], "created_at": r.data["created_at"]}
            for r in store.query(PARTITION, descending=True, limit=limit)]


@app.post("/api/notes", status_code=201)
def add_note(req: NoteRequest, store: StoreDep) -> dict:
    note = {"id": uuid.uuid4().hex[:8], "text": req.text, "created_at": datetime.now(UTC).isoformat(timespec="seconds")}
    store.put(PARTITION, f"{note['created_at']}#{note['id']}", note)
    log.info("note added id=%s", note["id"])
    return note
