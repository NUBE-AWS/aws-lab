"""aws-lab 구성도 — docs/images/architecture.png(전체) · alerting.png(경보 경로)를 만든다.

다시 그리기(Graphviz 필요):
    pip install diagrams==0.25.1
    python docs/diagrams/architecture.py
자원 ID · 계정 ID · 공인 IP 는 그림에 넣지 않는다.
"""
import os
from html import escape

from diagrams import Cluster, Diagram, Edge
from diagrams.aws.compute import ECR, EKS, Lambda
from diagrams.aws.cost import Budgets
from diagrams.aws.database import RDS
from diagrams.aws.integration import SNS, Eventbridge
from diagrams.aws.management import Cloudtrail, Cloudwatch
from diagrams.aws.network import ALB, NATGateway, Route53
from diagrams.aws.security import Cognito, Guardduty, SecretsManager
from diagrams.k8s.compute import Pod
from diagrams.onprem.client import Client, Users
from diagrams.onprem.gitops import Argocd
from diagrams.onprem.vcs import Github
from diagrams.saas.chat import Slack

FONT = "Malgun Gothic Bold"
INK = "#111111"
IMAGES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "images")

# GitHub README 는 그림을 폭 900px 안팎으로 줄여 보여 준다. 줄어든 뒤에도 읽히게 글자를 크고 굵고 진하게 둔다.
# 선의 글자 크기는 diagrams 가 선마다 13pt 로 덮어쓰므로 기본값을 여기서 바꾼다.
Edge._default_edge_attrs = {**Edge._default_edge_attrs, "fontname": FONT, "fontsize": "26", "fontcolor": INK}

graph_attr = {"fontname": FONT, "fontsize": "34", "fontcolor": INK, "pad": "0.3", "nodesep": "0.9",
              "ranksep": "1.4", "splines": "spline"}
node_attr = {"fontname": FONT, "fontsize": "28", "fontcolor": INK}
edge_attr = {"penwidth": "2"}
CLUSTER = {"fontname": FONT, "fontsize": "28", "fontcolor": INK, "labeljust": "l"}


def icon(cls, text):
    """아이콘과 이름을 HTML 표 하나로 묶은 노드.

    diagrams 기본 노드는 크기가 아이콘 폭(1.4in)에 고정돼 있어 긴 이름이 상자 밖으로 나간다.
    표로 묶으면 Graphviz 가 이름까지 포함한 크기로 자리를 잡아 묶음 상자 안에 들어간다."""
    src = cls._load_icon(cls).replace("\\", "/")
    lines = "<BR/>".join(escape(line) for line in text.split("\n"))
    label = (f'<<TABLE BORDER="0" CELLSPACING="6" CELLPADDING="0">'
             f'<TR><TD FIXEDSIZE="TRUE" WIDTH="96" HEIGHT="96"><IMG SRC="{src}" SCALE="TRUE"/></TD></TR>'
             f'<TR><TD>{lines}</TD></TR></TABLE>>')
    return cls(label, shape="plaintext", image="", fixedsize="false", width="0", height="0")

with Diagram("aws-lab — EKS 위의 업무 앱 세 개", filename=os.path.join(IMAGES, "architecture"), outformat="png",
             show=False, direction="TB", graph_attr={**graph_attr, "nodesep": "0.35"}, node_attr=node_attr, edge_attr=edge_attr):
    with Cluster("바깥", graph_attr=CLUSTER):
        admins = icon(Users, "관리자 PC 2대\n(허용 주소만)")
        gh = icon(Github, "GitHub\nPR · Actions")

    with Cluster("AWS 서울 리전 · 계정 1개", graph_attr=CLUSTER):
        dns = icon(Route53, "Route 53\naws.nube.it.kr")
        login = icon(Cognito, "Cognito\nMFA 필수")

        with Cluster("VPC · 가용 영역 3개", graph_attr=CLUSTER):
            with Cluster("공개 서브넷", graph_attr=CLUSTER):
                alb = icon(ALB, "ALB · ACM TLS\nGateway API")
                nat = icon(NATGateway, "NAT 1개")
            with Cluster("사설 서브넷 — EKS (관리형 노드 2대 + Karpenter)", graph_attr=CLUSTER):
                eks = icon(EKS, "EKS API\n(허용 주소만)")
                argo = icon(Argocd, "Argo CD\nKyverno · ESO")
                with Cluster("업무 앱 — 기본 거부 NetworkPolicy", graph_attr=CLUSTER):
                    apps = [icon(Pod, "NetBox"), icon(Pod, "GLPI"), icon(Pod, "n8n")]
            with Cluster("DB 서브넷 — 인터넷 경로 없음", graph_attr=CLUSTER):
                db = icon(RDS, "RDS\nPostgreSQL 17 · MariaDB 11.8")

        with Cluster("비밀 · 이미지", graph_attr=CLUSTER):
            secrets = icon(SecretsManager, "Secrets Manager\n+ KMS")
            ecr = icon(ECR, "ECR 캐시")

    admins >> Edge(label="① 이름") >> dns
    admins >> Edge(label="② HTTPS", color="darkgreen") >> alb
    alb >> Edge(style="dashed", label="③ 로그인") >> login
    # 같은 이름표가 세 번 겹치지 않게 가운데 선에만 붙인다.
    for i, app in enumerate(apps):
        alb >> Edge(label="④ TLS 1.3" if i == 1 else "", color="darkgreen") >> app
        app >> Edge(label="⑤ TLS" if i == 1 else "", color="darkgreen") >> db
    argo >> Edge(label="비밀 가져오기") >> secrets
    argo >> Edge(label="이미지") >> ecr
    gh >> Edge(label="Terraform (OIDC)", color="purple") >> eks
    argo >> Edge(label="정의 받기", style="dashed", color="purple") >> nat >> Edge(style="dashed", color="purple") >> gh


with Diagram("aws-lab — 경보가 사람에게 닿는 경로", filename=os.path.join(IMAGES, "alerting"), outformat="png",
             show=False, direction="TB", graph_attr={**graph_attr, "nodesep": "0.35"}, node_attr=node_attr, edge_attr=edge_attr):
    with Cluster("경보 출처", graph_attr=CLUSTER):
        gd = icon(Guardduty, "GuardDuty\n런타임 탐지")
        trail = icon(Cloudtrail, "CloudTrail\n관리자 권한 사용")
        cw = icon(Cloudwatch, "CloudWatch\nSLO · 자원 경보")
        budget = icon(Budgets, "Budgets\n월 예산 알림")
    rules = icon(Eventbridge, "EventBridge 규칙")
    alerts = icon(SNS, "SNS\naws-lab-alerts")
    summary = icon(Lambda, "요약 Lambda\n(민감 값 가림)")
    summary_topic = icon(SNS, "SNS\n요약 주제")
    mail = icon(Client, "팀 그룹 메일")
    slack = icon(Slack, "Slack ops")

    gd >> rules
    trail >> rules
    rules >> alerts
    cw >> alerts
    budget >> alerts
    alerts >> Edge(label="원문") >> mail
    alerts >> summary >> summary_topic >> Edge(label="요약") >> mail
    summary >> Edge(label="요약") >> slack
