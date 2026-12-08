# NetBox 파드의 Django 셸(manage.py shell)에서 실행된다(#254). 호출: netbox-vpc-sync.sh
# 앞줄에 DATA(netbox-vpc-sync.sh 가 AWS 에서 읽어 만든 dict)가 붙어서 들어온다.
#
# - 넣는 것: VPC 대역(container), 서브넷 대역(active), ENI 의 사설 IP(서브넷 접두사 길이로, 예: /24).
# - 모두 태그 vpc-sync 를 붙인다. 이 스크립트는 이 태그가 붙은 것만 만들고 고친다(사람이 넣은 것은 건드리지 않는다).
# - 다시 돌 때 AWS 에 없어진 IP 는 지우지 않고 status 를 deprecated 로 바꾼다 — 품질 점검(2단계)에서 「사라진 자원의 IP」로 찾는다.
# - n8n 읽기 사용자(#254 2단계): DATA["reader_token"] 이 있으면 사용자 n8n-reader(로그인 불가)에 그 값으로 v1 토큰을 등록한다.
#   권한은 ipam Prefix · IPAddress 보기(view)만, 토큰은 쓰기 불가. 값이 같으면 그대로 두고, 바뀌었으면 옛 토큰을 지우고 새로 만든다.
#   v1 인 이유: 이 NetBox 설정에 v2 토큰에 필요한 API_TOKEN_PEPPERS 가 없다. n8n 은 「Authorization: Token <값>」으로 보낸다.
# - 모두 한 트랜잭션 — 중간에 실패하면 아무것도 바뀌지 않는다.
# - 출력은 마지막 RESULT 줄(개수 JSON)뿐. IP 는 찍지 않는다(Actions 로그가 공개).
import json
from collections import Counter

from django.db import transaction
from core.models import ObjectType
from extras.models import Tag
from ipam.models import IPAddress, Prefix
from users.models import ObjectPermission, Token, User

ROLE_KO = {"public": "공개", "private": "사설", "db": "DB"}


def subnet_role(name):
    # 10-network 의 서브넷 이름: aws-lab-dev-<public|private|db>-<AZ>
    for key in ROLE_KO:
        if f"-{key}-" in name:
            return ROLE_KO[key]
    return "기타"


def ip_kind(i):
    """ENI 종류 · 설명으로 이 IP 가 무엇인지 사람이 읽을 이름을 붙인다."""
    desc = i["desc"]
    if i["type"] == "nat_gateway":
        return "NAT 게이트웨이"
    if i["type"] == "vpc_endpoint":
        return "VPC 엔드포인트"
    if desc.startswith("ELB app/"):
        return "ALB"
    if desc.startswith("RDSNetworkInterface"):
        return "RDS"
    if desc.startswith("Amazon EKS"):
        return "EKS 컨트롤 플레인"
    if i["instance"] or desc.startswith("aws-K8S-"):
        # 노드의 첫 ENI(장치 번호 0)의 주 IP 가 노드 주소. 나머지는 VPC CNI 가 파드용으로 잡아 둔 IP(쓰는 것 + 예비).
        if i["device_index"] == 0 and i["primary"]:
            return "노드"
        return "노드 ENI 보조(파드용)"
    return f"기타({i['type']})"


def upsert_prefix(cidr, status, description):
    """태그가 붙은 같은 대역이 있으면 고치고, 없으면 만든다. 만들었으면 True."""
    p = Prefix.objects.filter(prefix=cidr, tags=tag).first()
    created = p is None
    if created:
        p = Prefix(prefix=cidr)
    if created or p.status != status or p.description != description:
        p.status, p.description = status, description
        p.full_clean()
        p.save()
        p.tags.add(tag)
    return created


with transaction.atomic():
    tag, _ = Tag.objects.get_or_create(
        slug="vpc-sync",
        defaults={"name": "vpc-sync", "color": "2196f3", "description": "AWS VPC 에서 UP 때 자동 수집(#254)"},
    )

    # 1. 대역 — VPC 하나 + 서브넷
    prefix_created = int(upsert_prefix(DATA["vpc"]["cidr"], "container", f"VPC {DATA['vpc']['name']}"))
    subnet_len = {}
    for s in DATA["subnets"]:
        subnet_len[s["id"]] = s["cidr"].split("/")[1]
        desc = f"{s['name']} ({subnet_role(s['name'])} · {s['az']})"
        prefix_created += int(upsert_prefix(s["cidr"], "active", desc))

    # 2. IP — 지금 AWS 에 있는 것은 active 로 만들거나 고친다
    existing = {str(a.address): a for a in IPAddress.objects.filter(tags=tag)}
    seen, kinds = set(), Counter()
    ip_created = ip_updated = 0
    for i in DATA["ips"]:
        address = f"{i['ip']}/{subnet_len.get(i['subnet'], '32')}"
        kind = ip_kind(i)
        kinds[kind] += 1
        desc = f"{kind} · {i['eni']}"[:200]
        seen.add(address)
        a = existing.get(address)
        if a is None:
            a = IPAddress(address=address, status="active", description=desc)
            a.full_clean()
            a.save()
            a.tags.add(tag)
            ip_created += 1
        elif a.status != "active" or a.description != desc:
            a.status, a.description = "active", desc
            a.save()
            ip_updated += 1

    # 3. 없어진 IP — 지우지 않고 deprecated
    ip_deprecated = 0
    for address, a in existing.items():
        if address not in seen and a.status != "deprecated":
            a.status = "deprecated"
            a.save()
            ip_deprecated += 1

    # 4. n8n 읽기 사용자 · 토큰
    reader = "건너뜀(토큰 값 없음)"
    if DATA.get("reader_token"):
        user, _ = User.objects.get_or_create(username="n8n-reader")
        if user.has_usable_password():
            user.set_unusable_password()
            user.save()
        perm, _ = ObjectPermission.objects.get_or_create(
            name="n8n-reader: IPAM 보기(#254)", defaults={"actions": ["view"]}
        )
        perm.object_types.set(ObjectType.objects.filter(app_label="ipam", model__in=["prefix", "ipaddress"]))
        perm.users.add(user)
        if Token.objects.filter(user=user, plaintext=DATA["reader_token"]).exists():
            reader = "그대로"
        else:
            Token.objects.filter(user=user).delete()
            t = Token(user=user, version=1, write_enabled=False, description="n8n NetBox 품질 점검(#254)")
            t.token = DATA["reader_token"]
            t.full_clean()
            t.save()
            reader = "등록"

print("RESULT " + json.dumps({
    "prefixes": 1 + len(DATA["subnets"]),
    "prefix_created": prefix_created,
    "ips": len(seen),
    "ip_created": ip_created,
    "ip_updated": ip_updated,
    "ip_deprecated": ip_deprecated,
    "kinds": dict(kinds),
    "reader": reader,
}, ensure_ascii=False))
