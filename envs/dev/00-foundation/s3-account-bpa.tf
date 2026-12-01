# 계정 단위 S3 퍼블릭 액세스 차단(#107)
#
# 버킷마다 거는 차단(상태 버킷 · CloudTrail 버킷 — 둘 다 이미 네 값 true)과 별개의 바깥 울타리다.
# 계정 설정은 이 계정의 「모든 리전 · 지금과 앞으로의 모든 버킷」에 걸린다 — 새 버킷이 차단을 빠뜨려도,
# 버킷 정책 · ACL 을 실수로(또는 탈취된 권한으로) 공개로 바꿔도 공개 접근은 무시된다.
#
# | 설정                     | 막는 것 |
# | block_public_acls        | 공개 ACL 을 새로 붙이는 호출(버킷 · 객체)을 거부 |
# | ignore_public_acls       | 이미 있는 공개 ACL 을 무시 |
# | block_public_policy      | 공개를 허용하는 버킷 정책을 새로 넣는 호출을 거부 |
# | restrict_public_buckets  | 이미 공개 정책이 있는 버킷은 AWS 서비스 · 이 계정 주체만 접근 |
#
# - 이 계정에 공개해야 할 버킷은 없다(정적 사이트 · 공개 파일 없음). 적용 전 확인(2026-12-01):
#   버킷 2개 모두 버킷 단위 차단 true, Access Analyzer(#87) 의 S3 외부 접근 결과 0건.
# - 요금 0, 계정 상태 변화 없음(Organizations 무관). 되돌리기는 이 자원 삭제.
# - 계정 ID 는 적지 않는다 — 생략하면 공급자의 호출 계정에 건다.

resource "aws_s3_account_public_access_block" "this" {
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}
