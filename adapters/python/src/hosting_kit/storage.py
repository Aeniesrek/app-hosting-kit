"""ストレージアダプター（約束事 6章）。

アプリが使える操作:
  store.put(pk, sk, data)              書き込み（同じキーは上書き）
  store.query(pk, descending, limit)   パーティション内を sk の文字列順で取得
  store.get(pk, sk)                    1件取得
  store.ping()                         接続確認

使用するデータストアは、app-hosting-kit が設定する環境変数 APP_CLOUD に応じて get_store() が選択する。
APP_CLOUD が未設定（ローカル実行・テスト）の場合はインメモリ実装を返す。
アプリケーションコードからクラウドの SDK（boto3 など）を直接呼ばないこと。

保存形式（全クラウド共通）:
  pk, sk     … 文字列キー（pk＝パーティションキー、sk＝ソートキー）
  data       … pk / sk と同じ階層にフラットに保存する（pk / sk / expires_at は data のキーに使用不可）
  expires_at … 有効期限（UNIX 時刻・秒）。ttl_days=0 の場合は付与しない
"""

from __future__ import annotations

import os
import threading
import time
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any, Protocol

RESERVED_FIELDS = frozenset({"pk", "sk", "expires_at"})
DAY_SECONDS = 24 * 60 * 60


@dataclass(frozen=True)
class Record:
    pk: str
    sk: str
    data: dict[str, Any] = field(default_factory=dict)
    expires_at: int | None = None  # UNIX 時刻（秒）。None なら期限なし


class Store(Protocol):
    def put(self, pk: str, sk: str, data: dict[str, Any], ttl_days: int | None = None) -> Record: ...
    def get(self, pk: str, sk: str) -> Record | None: ...
    def query(
        self, pk: str, *, descending: bool = False, limit: int = 100, sk_prefix: str | None = None
    ) -> list[Record]: ...
    def ping(self) -> bool: ...


class StorageConfigError(RuntimeError):
    """データストアの設定が不足している（app.yaml の storage.enabled が false など）。"""


def _check(pk: str, sk: str, data: dict[str, Any]) -> None:
    if not isinstance(pk, str) or not pk or not isinstance(sk, str) or not sk:
        raise ValueError("pk と sk は空でない文字列にしてください")
    bad = RESERVED_FIELDS & set(data)
    if bad:
        raise ValueError(f"data に {', '.join(sorted(bad))} は使用できません（アダプターの予約キー）")


def _check_limit(limit: int) -> None:
    if not isinstance(limit, int) or limit < 1:
        raise ValueError("limit は 1 以上の整数にしてください")


class _BaseStore:
    def __init__(self, ttl_days: int = 30, clock=time.time) -> None:
        if ttl_days < 0:
            raise ValueError("ttl_days は 0 以上にしてください")
        self._ttl_days = ttl_days
        self._clock = clock

    def _expires_at(self, ttl_days: int | None) -> int | None:
        days = self._ttl_days if ttl_days is None else ttl_days
        if days < 0:
            raise ValueError("ttl_days は 0 以上にしてください")
        return None if days == 0 else int(self._clock()) + days * DAY_SECONDS

    def _alive(self, rec: Record) -> bool:
        # クラウド側の TTL 削除は数時間〜数日遅れることがあるため、読み出し時にも期限切れを除外する
        return rec.expires_at is None or rec.expires_at > self._clock()


class MemoryStore(_BaseStore):
    """ローカル実行・テスト用のインメモリ実装。プロセス終了で消える。"""

    def __init__(self, ttl_days: int = 30, clock=time.time) -> None:
        super().__init__(ttl_days, clock)
        self._items: dict[tuple[str, str], Record] = {}
        self._lock = threading.Lock()

    def put(self, pk: str, sk: str, data: dict[str, Any], ttl_days: int | None = None) -> Record:
        _check(pk, sk, data)
        rec = Record(pk, sk, dict(data), self._expires_at(ttl_days))
        with self._lock:
            self._items[(pk, sk)] = rec
        return rec

    def get(self, pk: str, sk: str) -> Record | None:
        with self._lock:
            rec = self._items.get((pk, sk))
        return rec if rec is not None and self._alive(rec) else None

    def query(
        self, pk: str, *, descending: bool = False, limit: int = 100, sk_prefix: str | None = None
    ) -> list[Record]:
        _check_limit(limit)
        with self._lock:
            recs = [r for (p, _), r in self._items.items() if p == pk]
        recs = [r for r in recs if self._alive(r) and (sk_prefix is None or r.sk.startswith(sk_prefix))]
        recs.sort(key=lambda r: r.sk, reverse=descending)
        return recs[:limit]

    def ping(self) -> bool:
        return True


def _from_dynamo(value: Any) -> Any:
    """DynamoDB の数値は Decimal で返ってくるので、int / float に直す。"""
    if isinstance(value, Decimal):
        return int(value) if value == value.to_integral_value() else float(value)
    if isinstance(value, list):
        return [_from_dynamo(v) for v in value]
    if isinstance(value, dict):
        return {k: _from_dynamo(v) for k, v in value.items()}
    return value


def _to_dynamo(value: Any) -> Any:
    """float は DynamoDB に入らないので Decimal に直す。"""
    if isinstance(value, float):
        return Decimal(str(value))
    if isinstance(value, list):
        return [_to_dynamo(v) for v in value]
    if isinstance(value, dict):
        return {k: _to_dynamo(v) for k, v in value.items()}
    return value


class DynamoDBStore(_BaseStore):
    """DynamoDB 実装。テーブルは cloud/aws/app-base が作成する pk / sk の汎用テーブル（TTL 属性は expires_at）。"""

    def __init__(self, table_name: str, region: str | None = None, ttl_days: int = 30, clock=time.time) -> None:
        super().__init__(ttl_days, clock)
        import boto3  # AWS 実装でのみ必要

        self._table = boto3.resource("dynamodb", region_name=region).Table(table_name)

    def _record(self, item: dict[str, Any]) -> Record:
        item = _from_dynamo(item)
        exp = item.pop("expires_at", None)
        return Record(item.pop("pk"), item.pop("sk"), item, int(exp) if exp is not None else None)

    def put(self, pk: str, sk: str, data: dict[str, Any], ttl_days: int | None = None) -> Record:
        _check(pk, sk, data)
        exp = self._expires_at(ttl_days)
        item = {**_to_dynamo(dict(data)), "pk": pk, "sk": sk}
        if exp is not None:
            item["expires_at"] = exp
        self._table.put_item(Item=item)
        return Record(pk, sk, dict(data), exp)

    def get(self, pk: str, sk: str) -> Record | None:
        item = self._table.get_item(Key={"pk": pk, "sk": sk}).get("Item")
        if item is None:
            return None
        rec = self._record(item)
        return rec if self._alive(rec) else None

    def query(
        self, pk: str, *, descending: bool = False, limit: int = 100, sk_prefix: str | None = None
    ) -> list[Record]:
        from boto3.dynamodb.conditions import Key

        _check_limit(limit)
        cond = Key("pk").eq(pk)
        if sk_prefix is not None:
            cond = cond & Key("sk").begins_with(sk_prefix)
        out: list[Record] = []
        kwargs: dict[str, Any] = {"KeyConditionExpression": cond, "ScanIndexForward": not descending}
        # 期限切れを除外するため、limit 件に達するまでページングする
        while len(out) < limit:
            resp = self._table.query(Limit=limit, **kwargs)
            out.extend(r for r in (self._record(i) for i in resp.get("Items", [])) if self._alive(r))
            if "LastEvaluatedKey" not in resp:
                break
            kwargs["ExclusiveStartKey"] = resp["LastEvaluatedKey"]
        return out[:limit]

    def ping(self) -> bool:
        self._table.load()  # DescribeTable。接続できなければ例外
        return True


def get_store() -> Store:
    """環境変数 APP_CLOUD に応じたデータストア実装を返す。"""
    cloud = os.getenv("APP_CLOUD", "").strip().lower()
    ttl_days = int(os.getenv("APP_TTL_DAYS", "30"))
    if cloud in ("", "local", "memory"):
        return MemoryStore(ttl_days=ttl_days)
    if cloud == "aws":
        table = os.getenv("APP_TABLE_NAME")
        if not table:
            raise StorageConfigError("APP_TABLE_NAME が未設定です（app.yaml の storage.enabled が false か、デプロイ設定の不足）")
        return DynamoDBStore(table, region=os.getenv("AWS_REGION"), ttl_days=ttl_days)
    raise StorageConfigError(f"APP_CLOUD={cloud} はこのバージョンのアダプターでは未対応です")
