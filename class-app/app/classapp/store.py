"""Workflow state in DynamoDB. One table:

  pk RUN#<id>     sk RUN              the run: status and every step's result, as one JSON document
  pk RUN#<id>     sk EVT#<time>#<n>   run history: one item per thing that happened
  pk LIMIT#model  sk <yyyy-mm-dd>     model calls made today, for the daily limit

MemoryStore has the same methods, for tests and local runs.
"""
import datetime
import itertools
import json
import threading
import time
import uuid

from .settings import settings


class DailyLimitReached(Exception):
    pass


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")


def new_run_id():
    return time.strftime("%Y%m%d-%H%M%S", time.gmtime()) + "-" + uuid.uuid4().hex[:4]


class DynamoStore:
    def __init__(self, table_name=None):
        from . import aws
        self._db = aws.client("dynamodb", "app")
        self._table = table_name or settings.table_name
        self._seq = itertools.count()

    def put_run(self, run):
        run["updated_at"] = now_iso()
        self._db.put_item(TableName=self._table, Item={
            "pk": {"S": f"RUN#{run['run_id']}"}, "sk": {"S": "RUN"},
            "created_at": {"S": run["created_at"]}, "doc": {"S": json.dumps(run, default=str)},
        })

    def get_run(self, run_id):
        item = self._db.get_item(TableName=self._table, Key={"pk": {"S": f"RUN#{run_id}"}, "sk": {"S": "RUN"}}).get("Item")
        return json.loads(item["doc"]["S"]) if item else None

    def list_runs(self, limit=50):
        runs, kwargs = [], {"TableName": self._table, "FilterExpression": "sk = :r", "ExpressionAttributeValues": {":r": {"S": "RUN"}}}
        while True:
            page = self._db.scan(**kwargs)
            runs += [json.loads(i["doc"]["S"]) for i in page["Items"]]
            if "LastEvaluatedKey" not in page:
                break
            kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]
        return sorted(runs, key=lambda r: r["created_at"], reverse=True)[:limit]

    def add_event(self, run_id, kind, **data):
        at = now_iso()
        self._db.put_item(TableName=self._table, Item={
            "pk": {"S": f"RUN#{run_id}"}, "sk": {"S": f"EVT#{at}#{next(self._seq):06d}"},
            "doc": {"S": json.dumps({"at": at, "kind": kind, **data}, default=str)},
        })

    def events(self, run_id):
        out, kwargs = [], {"TableName": self._table, "KeyConditionExpression": "pk = :p AND begins_with(sk, :e)",
                           "ExpressionAttributeValues": {":p": {"S": f"RUN#{run_id}"}, ":e": {"S": "EVT#"}}}
        while True:
            page = self._db.query(**kwargs)
            out += [json.loads(i["doc"]["S"]) for i in page["Items"]]
            if "LastEvaluatedKey" not in page:
                return out
            kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]

    def count_model_call(self, limit):
        """Counts one model call against today's limit, or raises DailyLimitReached."""
        day = time.strftime("%Y-%m-%d", time.gmtime())
        try:
            self._db.update_item(
                TableName=self._table, Key={"pk": {"S": "LIMIT#model"}, "sk": {"S": day}},
                UpdateExpression="ADD calls :one", ConditionExpression="attribute_not_exists(calls) OR calls < :limit",
                ExpressionAttributeValues={":one": {"N": "1"}, ":limit": {"N": str(limit)}},
            )
        except self._db.exceptions.ConditionalCheckFailedException:
            raise DailyLimitReached(f"The app has made {limit} model calls today, its daily limit.")


class MemoryStore:
    def __init__(self):
        self.runs, self.evts, self.calls = {}, {}, {}
        self._lock = threading.Lock()

    def put_run(self, run):
        run["updated_at"] = now_iso()
        self.runs[run["run_id"]] = json.loads(json.dumps(run, default=str))

    def get_run(self, run_id):
        r = self.runs.get(run_id)
        return json.loads(json.dumps(r)) if r else None

    def list_runs(self, limit=50):
        return sorted(self.runs.values(), key=lambda r: r["created_at"], reverse=True)[:limit]

    def add_event(self, run_id, kind, **data):
        self.evts.setdefault(run_id, []).append({"at": now_iso(), "kind": kind, **data})

    def events(self, run_id):
        return list(self.evts.get(run_id, []))

    def count_model_call(self, limit):
        day = time.strftime("%Y-%m-%d", time.gmtime())
        with self._lock:
            if self.calls.get(day, 0) >= limit:
                raise DailyLimitReached(f"The app has made {limit} model calls today, its daily limit.")
            self.calls[day] = self.calls.get(day, 0) + 1
