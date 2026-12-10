"""aws-lab 구성도 — docs/images/architecture.png(전체) · alerting.png(경보 경로)를 만든다.

다시 그리기(Graphviz 필요):
    pip install diagrams==0.25.1
    python docs/diagrams/architecture.py
자원 ID · 계정 ID · 공인 IP 는 그림에 넣지 않는다.
"""
import os

from diagrams import Cluster, Diagram, Edge, Node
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

FONT = "Malgun Gothic"
IMAGES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "images")

# GitHub README 는 그림을 폭 900px 안팎으로 줄여 보여 준다. 줄어든 뒤에도 읽히게 글자를 크게 둔다.
# diagrams 는 아이콘 노드의 높이를 13pt 글자 기준(1.9in + 줄마다 0.4in)으로 잡고, 선의 글자 크기는
# 선마다 13pt 로 덮어쓴다 — 그래서 두 기본값을 여기서 바꾼다.
Node._height = 2.3
Edge._default_edge_attrs = {**Edge._default_edge_attrs, "fontname": FONT, "fontsize": "22"}

graph_attr = {"fontname": FONT, "fontsize": "34", "pad": "0.3", "nodesep": "0.9", "ranksep": "1.6", "splines": "spline"}
node_attr = {"fontname": FONT, "fontsize": "24", "imagepos": "tc"}
edge_attr = {"penwidth": "2"}
CLUSTER = {"fontname": FONT, "fontsize": "24", "labeljust": "l"}

with Diagram("aws-lab — EKS 위의 업무 앱 세 개", filename=os.path.join(IMAGES, "architecture"), outformat="png",
             show=False, direction="TB", graph_attr={**graph_attr, "nodesep": "1.3"}, node_attr=node_attr, edge_attr=edge_attr):
    with Cluster("바깥", graph_attr=CLUSTER):
        admins = Users("관리자 PC 2대\n(허용 주소만)")
        gh = Github("GitHub\nPR · Actions")

    with Cluster("AWS 서울 리전 · 계정 1개", graph_attr=CLUSTER):
        dns = Route53("Route 53\naws.nube.it.kr")
        login = Cognito("Cognito\nMFA 필수")

        with Cluster("VPC · 가용 영역 3개", graph_attr=CLUSTER):
            with Cluster("공개 서브넷", graph_attr=CLUSTER):
                alb = ALB("ALB · ACM TLS\nGateway API")
                nat = NATGateway("NAT 1개")
            with Cluster("사설 서브넷 — EKS (관리형 노드 2대 + Karpenter)", graph_attr=CLUSTER):
                eks = EKS("EKS API\n(허용 주소만)")
                argo = Argocd("Argo CD\nKyverno · ESO")
                with Cluster("업무 앱 — 기본 거부 NetworkPolicy", graph_attr=CLUSTER):
                    apps = [Pod("NetBox"), Pod("GLPI"), Pod("n8n")]
            with Cluster("DB 서브넷 — 인터넷 경로 없음", graph_attr=CLUSTER):
                db = RDS("RDS\nPostgreSQL 17 · MariaDB 11.8")

        with Cluster("비밀 · 이미지", graph_attr=CLUSTER):
            secrets = SecretsManager("Secrets Manager\n+ KMS")
            ecr = ECR("ECR 캐시")

    admins >> Edge(label="① 이름") >> dns
    admins >> Edge(label="② HTTPS", color="darkgreen") >> alb
    alb >> Edge(style="dashed", label="③ 로그인") >> login
    alb >> Edge(label="④ TLS 1.3", color="darkgreen") >> apps
    apps >> Edge(label="⑤ TLS", color="darkgreen") >> db
    argo >> Edge(label="비밀 가져오기") >> secrets
    argo >> Edge(label="이미지") >> ecr
    gh >> Edge(label="Terraform (OIDC)", color="purple") >> eks
    argo >> Edge(label="정의 받기", style="dashed", color="purple") >> nat >> Edge(style="dashed", color="purple") >> gh


with Diagram("aws-lab — 경보가 사람에게 닿는 경로", filename=os.path.join(IMAGES, "alerting"), outformat="png",
             show=False, direction="LR", graph_attr=graph_attr, node_attr=node_attr, edge_attr=edge_attr):
    with Cluster("경보 출처", graph_attr=CLUSTER):
        gd = Guardduty("GuardDuty\n런타임 탐지")
        trail = Cloudtrail("CloudTrail\n관리자 권한 사용")
        cw = Cloudwatch("CloudWatch\nSLO · 자원 경보")
        budget = Budgets("Budgets\n월 예산 알림")
    rules = Eventbridge("EventBridge 규칙")
    alerts = SNS("SNS\naws-lab-alerts")
    summary = Lambda("요약 Lambda\n(민감 값 가림)")
    summary_topic = SNS("SNS\n요약 주제")
    mail = Client("팀 그룹 메일")
    slack = Slack("Slack ops")

    gd >> rules
    trail >> rules
    rules >> alerts
    cw >> alerts
    budget >> alerts
    alerts >> Edge(label="원문") >> mail
    alerts >> summary >> summary_topic >> Edge(label="요약") >> mail
    summary >> Edge(label="요약") >> slack
