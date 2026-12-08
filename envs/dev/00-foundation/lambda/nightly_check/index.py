"""야간 점검 Lambda — 매일 23:00(KST) 서울 리전에 남은 과금 자원을 세어 경보 주제로 알린다.

- EventBridge Scheduler 가 부른다(nightly-check.tf). GitHub 예약 실행이 몇 시간씩 늦거나 빠져 옮겼다(#250).
- 조회만 한다. 자동으로 지우지 않는다(일부러 켜 둔 날의 사고 방지).
- 남은 자원이 있으면 aws-lab-alerts 로 「aws-lab Nightly Leftover」를 보낸다. 모양은 경보 요약 Lambda
  (lambda/alert_summary/index.py)의 허용 목록과 같아야 한다. 종류 · 개수만 보낸다(자원 ID · 주소 없음).
- 조회가 하나라도 실패하면 예외로 끝낸다 — 「남은 자원 0개」로 잘못 보고하는 것이 비용 경보에서 가장 나쁜 실패다.
  실패는 Lambda Errors 경보(nightly-check.tf)로 안다.
"""

import json
import os
from datetime import datetime, timezone

import boto3

DETAIL_TYPE = "aws-lab Nightly Leftover"
SOURCE = "aws-lab.nightly"
SUBJECT = "[aws-lab] nightly check: billable resources left"


def _count_pages(client, op, key, **kwargs):
    """페이지를 넘기며 key 목록의 길이를 더한다."""
    n = 0
    for page in client.get_paginator(op).paginate(**kwargs):
        n += len(page.get(key, []))
    return n


def count_resources(session):
    """종류별 개수. 키는 notify-alert.sh 시절과 같은 짧은 이름(경보 요약이 그대로 받는다)."""
    ec2 = session.client("ec2")
    eks = session.client("eks")
    rds = session.client("rds")
    elbv2 = session.client("elbv2")

    instances = 0
    for page in ec2.get_paginator("describe_instances").paginate(
        Filters=[{"Name": "instance-state-name", "Values": ["pending", "running"]}]
    ):
        for r in page.get("Reservations", []):
            instances += len(r.get("Instances", []))

    db = 0
    for page in rds.get_paginator("describe_db_instances").paginate():
        db += sum(1 for i in page.get("DBInstances", []) if i.get("DBInstanceStatus") != "deleting")

    return {
        "eks": _count_pages(eks, "list_clusters", "clusters"),
        "nat-gateway": _count_pages(
            ec2,
            "describe_nat_gateways",
            "NatGateways",
            Filters=[{"Name": "state", "Values": ["pending", "available"]}],
        ),
        "ec2": instances,
        "rds": db,
        "load-balancer": _count_pages(elbv2, "describe_load_balancers", "LoadBalancers"),
        "ebs-volume": _count_pages(
            ec2, "describe_volumes", "Volumes", Filters=[{"Name": "status", "Values": ["available"]}]
        ),
        # 공인 IPv4 는 연결 여부와 관계없이 시간당 과금. describe_addresses 는 페이지가 없다.
        "elastic-ip": len(ec2.describe_addresses().get("Addresses", [])),
    }


def build_message(counts, now):
    left = {k: v for k, v in counts.items() if v > 0}
    return {
        "detail-type": DETAIL_TYPE,
        "source": SOURCE,
        "detail": {"counts": left, "time": now},
    }


def handler(event, context, session=None):
    session = session or boto3.session.Session()
    counts = count_resources(session)
    total = sum(counts.values())
    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    if total > 0:
        session.client("sns").publish(
            TopicArn=os.environ["TOPIC_ARN"],
            Subject=SUBJECT,
            Message=json.dumps(build_message(counts, now), ensure_ascii=False),
        )

    result = {"total": total, "counts": counts, "published": total > 0}
    print(json.dumps(result))
    return result
