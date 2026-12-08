"""야간 점검 Lambda 단위 시험 — AWS 없이 가짜 클라이언트로 개수 · 발행 · 실패 처리만 본다.

실행: py -I -m unittest discover -s envs/dev/00-foundation/lambda/nightly_check -v
boto3 가 없어도 돈다(가짜 모듈). zip 에는 index.py 만 들어간다.
"""

import json
import os
import sys
import types
import unittest
from unittest import mock

sys.modules.setdefault("boto3", types.SimpleNamespace(session=types.SimpleNamespace(Session=None)))

import index  # noqa: E402

PAGES = {
    "list_clusters": [{"clusters": ["aws-lab-dev"]}],
    "describe_nat_gateways": [{"NatGateways": []}],
    "describe_instances": [
        {"Reservations": [{"Instances": [{}, {}]}]},
        {"Reservations": [{"Instances": [{}]}]},
    ],
    "describe_db_instances": [
        {"DBInstances": [{"DBInstanceStatus": "available"}, {"DBInstanceStatus": "deleting"}]}
    ],
    "describe_load_balancers": [{"LoadBalancers": [{}]}],
    "describe_volumes": [{"Volumes": []}],
}


class FakeClient:
    def __init__(self, pages, addresses, fail_op=None):
        self.pages, self.addresses, self.fail_op = pages, addresses, fail_op
        self.published = []

    def get_paginator(self, op):
        if op == self.fail_op:
            raise RuntimeError("AccessDenied")
        pages = self.pages[op]
        return types.SimpleNamespace(paginate=lambda **kw: iter(pages))

    def describe_addresses(self):
        return {"Addresses": self.addresses}

    def publish(self, **kw):
        self.published.append(kw)


class FakeSession:
    def __init__(self, pages=PAGES, addresses=(), fail_op=None):
        self.client_obj = FakeClient(pages, list(addresses), fail_op)

    def client(self, name):
        return self.client_obj


@mock.patch.dict(os.environ, {"TOPIC_ARN": "arn:aws:sns:ap-northeast-2:111122223333:aws-lab-alerts"})
class HandlerTest(unittest.TestCase):
    def test_counts_and_publishes_only_nonzero_kinds(self):
        s = FakeSession(addresses=[{"AllocationId": "eipalloc-x"}])
        r = index.handler({}, None, session=s)
        self.assertEqual(r["counts"]["ec2"], 3)  # 페이지 두 개를 더한다
        self.assertEqual(r["counts"]["rds"], 1)  # deleting 은 뺀다
        self.assertEqual(r["total"], 1 + 3 + 1 + 1 + 1)
        (pub,) = s.client_obj.published
        msg = json.loads(pub["Message"])
        self.assertEqual(msg["detail-type"], "aws-lab Nightly Leftover")
        self.assertEqual(msg["source"], "aws-lab.nightly")
        self.assertEqual(
            msg["detail"]["counts"],
            {"eks": 1, "ec2": 3, "rds": 1, "load-balancer": 1, "elastic-ip": 1},
        )
        self.assertNotIn("eipalloc-x", pub["Message"])  # 자원 ID 는 보내지 않는다

    def test_nothing_left_publishes_nothing(self):
        empty = {k: [{list(v[0].keys())[0]: []}] for k, v in PAGES.items()}
        s = FakeSession(pages=empty)
        r = index.handler({}, None, session=s)
        self.assertEqual(r["total"], 0)
        self.assertEqual(s.client_obj.published, [])

    def test_query_failure_raises_instead_of_reporting_zero(self):
        s = FakeSession(fail_op="describe_instances")
        with self.assertRaises(RuntimeError):
            index.handler({}, None, session=s)
        self.assertEqual(s.client_obj.published, [])


if __name__ == "__main__":
    unittest.main()
