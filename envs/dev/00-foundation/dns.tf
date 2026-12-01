# AWS 쪽 공개 DNS 영역과 진입 인증서(설계 3.5 · 4.5, #44 결정 1 · #94)
#
# - nube.it.kr 전체가 아니라 하위 도메인 aws.nube.it.kr 만 이 계정의 Route 53 이 맡는다.
# - 위임(#131): 가비아 → DR 계정 Route 53 영역 nube.it.kr(팀 소유) → 그 영역의 「aws NS」 4줄 → 이 영역.
#   처음엔 팀 DNS(ns1)에서 위임하려 했으나, ns1 은 사설 주소라 공개에서 닿지 않아 DR 영역으로 바꿨다.
#   확인은 사내 DNS 를 거치지 않는 공개 조회(DoH)로 한다 — 사내망은 53번 질의를 UDP · TCP 모두 가로챈다.
#     (Invoke-RestMethod "https://dns.google/resolve?name=aws.nube.it.kr&type=NS").Answer
# - 호스트 이름은 <서비스>.aws.nube.it.kr(온프레미스 <서비스>.k8s.nube.it.kr 에 대응). external-dns 는 이 영역만 다룬다.
# - 00-foundation(상시)에 두는 이유: 영역을 지우고 다시 만들면 네임서버 4개가 바뀌어 DR 영역의 위임을 매번 고쳐야 한다.
# - 비용: 영역 하나 월 0.50달러 + 질의 요금(소액). 공개 ACM 인증서는 무료.

variable "dns_zone_name" {
  description = "Public hosted zone for AWS-side host names (<service>.aws.nube.it.kr). Delegated from the team zone nube.it.kr in the DR account (#131)."
  type        = string
  default     = "aws.nube.it.kr"
}

resource "aws_route53_zone" "aws" {
  name    = var.dns_zone_name
  comment = "aws-lab public zone, delegated from the DR account zone nube.it.kr (#131)"
}

# --- 진입 인증서(#94) ---
#
# - *.aws.nube.it.kr 한 장으로 AWS 쪽 호스트 이름을 모두 덮는다. 꼭대기(aws.nube.it.kr)는 넣지 않는다 —
#   쓰는 곳이 없고, external-dns 도 꼭대기를 바꾸지 못하게 했다(#89).
# - 와일드카드인 이유(보안): 공개 인증서는 인증서 투명성(CT) 로그에 영원히 공개된다. 서비스마다 인증서를 받으면
#   netbox.aws.nube.it.kr 같은 서비스 이름 목록이 누구에게나 보인다. 와일드카드는 「*.aws.nube.it.kr」만 남긴다.
# - 리전: ALB 와 같은 서울(공급자 기본 리전). us-east-1 인증서는 CloudFront 용이라 ALB 에 붙지 않는다.
# - DNS 검증: ACM 이 준 CNAME 을 이 영역에 만들고, 발급될 때까지 기다린다. 이 CNAME 은 지우지 않는다 —
#   갱신 · 새 발급 모두 같은 레코드로 다시 검증하므로, 위임(#131)이 끊기거나 레코드가 없으면 실패한다.
# - ⚠️ 자동 갱신의 한계: 공개 인증서는 198일 유효, ACM 은 만료 45일 전 한 번 「CNAME 이 있고 + 그 순간 AWS 서비스(ALB)에
#   붙어 있는지」를 본다. ALB 를 매일 지우므로 그때 클러스터가 꺼져 있으면 갱신되지 않는다(ACM 문서, 2026-12-01 조회).
#   만료 전 대처: terraform apply -replace=aws_acm_certificate.aws_wildcard(새 것을 먼저 만든 뒤 바꿈). #94 댓글 참고.
# - 개인 키는 ACM 이 보관하고 내보낼 수 없다(공개 인증서). 저장소 · 상태에 키가 남지 않는다.
# - create_before_destroy: 인증서를 바꿀 때 새 것을 먼저 만들어 ALB 가 인증서 없이 남는 순간을 막는다.

resource "aws_acm_certificate" "aws_wildcard" {
  domain_name       = "*.${var.dns_zone_name}"
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = {
    for o in aws_acm_certificate.aws_wildcard.domain_validation_options : o.domain_name => {
      name   = o.resource_record_name
      type   = o.resource_record_type
      record = o.resource_record_value
    }
  }

  zone_id         = aws_route53_zone.aws.zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = 60
  records         = [each.value.record]
  allow_overwrite = true
}

# 발급 대기. 출력 certificate_arn 은 이 자원에서 낸다 — 인증서 자원에서 바로 내면 발급 전 값이 25-addons 로 넘어간다.
# 대기 한도: 기본 75분 대신 30분. 위임이 살아 있으면 보통 몇 분이면 끝나고, 길게 기다리면 CI 적용(동시 실행 1개)이
# 그동안 다른 병합을 막는다. 시간 초과면 위임(#131)부터 확인하고 다시 적용한다(인증서는 남아 있어 다시 기다리기만 함).
resource "aws_acm_certificate_validation" "aws_wildcard" {
  certificate_arn         = aws_acm_certificate.aws_wildcard.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]

  timeouts {
    create = "30m"
  }
}
