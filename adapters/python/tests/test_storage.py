"""ストレージアダプターの仕様（約束事 6章）を、全クラウドの実装に同じテストで検証する。

DynamoDB は moto（AWS のモック）で動かす。実際の AWS には接続しない。
"""

from __future__ import annotations

import boto3
import pytest
from moto import mock_aws

from hosting_kit.storage import DAY_SECONDS, DynamoDBStore, MemoryStore, StorageConfigError, get_store

TABLE = "test-prod-data"
NOW = 1_800_000_000


class Clock:
    def __init__(self) -> None:
        self.now = NOW

    def __call__(self) -> float:
        return self.now


def _create_table() -> None:
    # cloud/aws/app-base が作成するテーブルと同じ定義（pk / sk、TTL 属性は expires_at）
    ddb = boto3.client("dynamodb", region_name="ap-northeast-1")
    ddb.create_table(
        TableName=TABLE,
        BillingMode="PAY_PER_REQUEST",
        KeySchema=[{"AttributeName": "pk", "KeyType": "HASH"}, {"AttributeName": "sk", "KeyType": "RANGE"}],
        AttributeDefinitions=[
            {"AttributeName": "pk", "AttributeType": "S"},
            {"AttributeName": "sk", "AttributeType": "S"},
        ],
    )


@pytest.fixture(autouse=True)
def fake_aws_credentials(monkeypatch):
    for k in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN"):
        monkeypatch.setenv(k, "testing")
    monkeypatch.setenv("AWS_DEFAULT_REGION", "ap-northeast-1")
    monkeypatch.delenv("AWS_PROFILE", raising=False)


@pytest.fixture(params=["memory", "aws"])
def env(request):
    """(store, clock) を返す。クラウドごとの実装に同じテストを実行する。"""
    clock = Clock()
    if request.param == "memory":
        yield MemoryStore(ttl_days=30, clock=clock), clock
    else:
        with mock_aws():
            _create_table()
            yield DynamoDBStore(TABLE, region="ap-northeast-1", ttl_days=30, clock=clock), clock


def test_put_and_get(env):
    store, _ = env
    store.put("SCORE", "0001200#a", {"name": "hiro", "score": 1200, "ratio": 0.5, "tags": ["x"]})
    rec = store.get("SCORE", "0001200#a")
    assert rec is not None
    assert rec.data == {"name": "hiro", "score": 1200, "ratio": 0.5, "tags": ["x"]}
    assert isinstance(rec.data["score"], int)  # Decimal のまま返さない
    assert rec.expires_at == NOW + 30 * DAY_SECONDS
    assert store.get("SCORE", "nothing") is None


def test_put_overwrites_same_key(env):
    store, _ = env
    store.put("P", "1", {"v": 1})
    store.put("P", "1", {"v": 2})
    assert store.get("P", "1").data == {"v": 2}


def test_query_orders_by_sk_string(env):
    store, _ = env
    for sk in ["0000090#b", "0000100#a", "0001200#c"]:
        store.put("SCORE", sk, {"sk_copy": sk})
    store.put("OTHER", "zzz", {})
    asc = [r.sk for r in store.query("SCORE")]
    desc = [r.sk for r in store.query("SCORE", descending=True, limit=2)]
    assert asc == ["0000090#b", "0000100#a", "0001200#c"]
    assert desc == ["0001200#c", "0000100#a"]


def test_query_with_prefix(env):
    store, _ = env
    store.put("USER#1", "TODO#2026-01", {})
    store.put("USER#1", "TODO#2026-02", {})
    store.put("USER#1", "NOTE#2026-01", {})
    assert [r.sk for r in store.query("USER#1", sk_prefix="TODO#")] == ["TODO#2026-01", "TODO#2026-02"]


def test_expired_records_are_hidden_on_read(env):
    store, clock = env
    store.put("P", "old", {}, ttl_days=1)
    store.put("P", "new", {}, ttl_days=10)
    clock.now = NOW + 2 * DAY_SECONDS  # クラウド側の TTL 削除がまだ実行されていない状態
    assert store.get("P", "old") is None
    assert [r.sk for r in store.query("P")] == ["new"]


def test_ttl_zero_keeps_forever(env):
    store, clock = env
    rec = store.put("P", "keep", {}, ttl_days=0)
    assert rec.expires_at is None
    clock.now = NOW + 10_000 * DAY_SECONDS
    assert store.get("P", "keep") is not None


def test_rejects_reserved_field_names_and_bad_input(env):
    store, _ = env
    with pytest.raises(ValueError):
        store.put("P", "1", {"expires_at": 1})
    with pytest.raises(ValueError):
        store.put("", "1", {})
    with pytest.raises(ValueError):
        store.query("P", limit=0)


def test_ping(env):
    store, _ = env
    assert store.ping() is True


def test_reads_existing_breakout_items():
    """アダプター導入前の breakout が書き込んだ形式（属性がフラット）をそのまま読めること（移行時の互換性）。"""
    with mock_aws():
        _create_table()
        boto3.resource("dynamodb", region_name="ap-northeast-1").Table(TABLE).put_item(
            Item={
                "pk": "SCORE",
                "sk": "0001200#2026-12-20T10:00:00Z#ab12",
                "id": "ab12",
                "name": "hiro",
                "score": 1200,
                "created_at": "2026-12-20T10:00:00Z",
                "expires_at": NOW + DAY_SECONDS,
            }
        )
        store = DynamoDBStore(TABLE, region="ap-northeast-1", clock=Clock())
        [rec] = store.query("SCORE", descending=True, limit=10)
        assert rec.data == {"id": "ab12", "name": "hiro", "score": 1200, "created_at": "2026-12-20T10:00:00Z"}


def test_get_store_picks_cloud(monkeypatch):
    monkeypatch.delenv("APP_CLOUD", raising=False)
    assert isinstance(get_store(), MemoryStore)

    monkeypatch.setenv("APP_CLOUD", "aws")
    monkeypatch.delenv("APP_TABLE_NAME", raising=False)
    with pytest.raises(StorageConfigError):
        get_store()  # app.yaml で storage.enabled: false の場合

    monkeypatch.setenv("APP_TABLE_NAME", TABLE)
    monkeypatch.setenv("AWS_REGION", "ap-northeast-1")
    with mock_aws():
        assert isinstance(get_store(), DynamoDBStore)

    monkeypatch.setenv("APP_CLOUD", "azure")
    with pytest.raises(StorageConfigError):
        get_store()
