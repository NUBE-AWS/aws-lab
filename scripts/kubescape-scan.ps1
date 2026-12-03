#Requires -Version 7.0
<#
.SYNOPSIS
  켜진 aws-lab 클러스터를 Kubescape 로 한 번 점검한다(#213) — 사람 PC 에서, 읽기만.

.DESCRIPTION
  - 기준(framework)마다 한 번씩 `kubescape scan framework` 를 돌려 JSON · HTML 보고서를 저장소 밖 폴더에 남기고,
    기준별 점수 · 실패 통제 수만 화면에 낸다(#213 에 붙일 요약).
  - 보고서에는 자원 이름 · 약점이 그대로 들어 있다 → 저장소 안 경로에는 쓰지 않는다(공개 저장소, 아래에서 막음).
  - 결과를 Kubescape 클라우드로 보내지 않는다(--keep-local, --submit 안 씀). 버전 확인 요청도 끈다(KS_SKIP_UPDATE_CHECK).
  - 이미지 취약점 점검(--scan-images)은 하지 않는다 — 이미지는 ECR 스캔(#128)이 맡는다.
  - 클러스터를 바꾸지 않는다: Kubescape CLI 는 API 를 읽기만 한다. kubeconfig 는 사람의 것을 그대로 쓴다.

  Kubescape 설치(문서: https://kubescape.io/docs/install-cli/) — 이 스크립트는 설치하지 않는다:
    iwr -useb https://raw.githubusercontent.com/kubescape/kubescape/master/install.ps1 | iex
    (또는 choco install kubescape / scoop install kubescape — 커뮤니티 패키지라 늦을 수 있음)

.EXAMPLE
  .\scripts\kubescape-scan.ps1
  .\scripts\kubescape-scan.ps1 -OutDir D:\k8s-template\stage5\scan-2026-12-03 -Frameworks nsa
#>
[CmdletBinding()]
param(
    # 보고서를 둘 곳(저장소 밖). 기본: D 드라이브 작업 폴더의 날짜별 폴더.
    [string]$OutDir = "D:\k8s-template\stage5\scan-$(Get-Date -Format yyyy-MM-dd)\kubescape",

    # 기준 이름은 `kubescape list frameworks` 로 확인(2026-12-02 문서: nsa · mitre · cis-eks-t1.7.0).
    [string[]]$Frameworks = @('nsa', 'mitre', 'cis-eks-t1.7.0'),

    # 다른 클러스터를 점검하지 않도록 kubectl 현재 컨텍스트가 이 이름이어야 한다.
    [string]$Context = 'aws-lab-dev'
)

$ErrorActionPreference = 'Stop'

# 1) 도구 확인 — 설치는 사람이 한다.
if (-not (Get-Command kubescape -ErrorAction SilentlyContinue)) {
    Write-Error "kubescape 가 없습니다. 설치: iwr -useb https://raw.githubusercontent.com/kubescape/kubescape/master/install.ps1 | iex  (https://kubescape.io/docs/install-cli/)"
}
if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
    Write-Error 'kubectl 이 없습니다.'
}

# 2) 대상 클러스터 확인 — 현재 컨텍스트가 aws-lab 이 아니면 멈춘다.
$current = (kubectl config current-context).Trim()
if ($current -ne $Context) {
    Write-Error "kubectl 현재 컨텍스트가 '$current' 입니다. '$Context' 로 바꾼 뒤 다시 실행하세요(kubectl config use-context $Context)."
}
kubectl get --raw /readyz | Out-Null   # 클러스터가 꺼져 있으면(매일 DOWN 뒤) 여기서 멈춘다

# 3) 보고서 위치 — 저장소 안이면 거부(공개 저장소에 약점 · 자원 이름이 올라가지 않게).
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$outFull = [System.IO.Path]::GetFullPath($OutDir)
if ($outFull.StartsWith($repoRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    Write-Error "보고서 폴더가 저장소 안입니다($outFull). 저장소 밖 경로를 -OutDir 로 주세요."
}
New-Item -ItemType Directory -Force -Path $outFull | Out-Null

$env:KS_SKIP_UPDATE_CHECK = 'true'
# cis-eks 는 클러스터 밖 AWS 자료(EKS 설명 · ECR 저장소 · IAM 정책별 연결)도 모은다 — 사람의 AWS 자격 증명(aws login)을 쓰고,
# 리전이 없으면 서울로. IAM 정책을 하나씩 조회해 이 기준만 약 8분 걸린다(2026-12-02 첫 실행: nsa · mitre 는 1분 안).
if (-not $env:AWS_REGION) { $env:AWS_REGION = 'ap-northeast-2' }

Write-Host "kubescape $(kubescape version 2>&1 | Select-Object -First 1)"
Write-Host "대상: $Context  /  보고서: $outFull"

# 4) 기준마다 점검. --format 에 여러 형식을 주면 --output 은 파일 이름의 바탕이 된다.
$summary = foreach ($fw in $Frameworks) {
    $base = Join-Path $outFull $fw
    Write-Host "`n== $fw 점검 중 …$(if ($fw -like 'cis-eks*') { ' (AWS IAM 조회로 약 8분)' })"
    $started = Get-Date
    kubescape scan framework $fw `
        --kube-context $Context `
        --format json,html --format-version v2 `
        --output $base `
        --keep-local | Out-Null
    $code = $LASTEXITCODE
    $files = Get-ChildItem -Path $outFull -Filter "$fw*" | Where-Object { $_.LastWriteTime -ge $started.AddSeconds(-5) }
    $json = $files | Where-Object Extension -eq '.json' | Select-Object -First 1

    # 5) 요약 — JSON 구조는 판마다 다를 수 있어 찾지 못하면 HTML 을 보라고만 한다(필드는 2026-12 실제 출력으로 확인할 것).
    $score = $null; $failed = $null
    if ($json) {
        try {
            $r = Get-Content $json.FullName -Raw | ConvertFrom-Json
            $s = $r.summaryDetails
            $fwInfo = @($s.frameworks) | Where-Object { $_.name -and $_.name -ieq $fw } | Select-Object -First 1
            $score = if ($fwInfo -and $null -ne $fwInfo.complianceScore) { $fwInfo.complianceScore } elseif ($null -ne $s.complianceScore) { $s.complianceScore } else { $s.score }
            if ($s.controls) {
                $failed = @($s.controls.PSObject.Properties.Value | Where-Object {
                        $st = if ($_.statusInfo) { $_.statusInfo.status } else { $_.status }
                        $st -eq 'failed'
                    }).Count
            }
        }
        catch { Write-Warning "$fw JSON 요약을 읽지 못했습니다 — HTML 보고서를 보세요." }
    }
    [pscustomobject]@{
        기준       = $fw
        종료코드   = $code
        점수       = if ($null -ne $score) { [math]::Round([double]$score, 1) } else { '?' }
        실패통제   = if ($null -ne $failed) { $failed } else { '?' }
        보고서     = ($files | ForEach-Object Name) -join ', '
    }
}

Write-Host "`n== 요약(#213 에 붙일 것 — 자원 이름 · 계정 정보 없이 이 표만)"
$summary | Format-Table -AutoSize
Write-Host "다음: HTML 보고서의 실패 통제를 「의도함(설계 근거) / 고칠 것 / 해당 없음」으로 분류해 #213 에 요약을 남긴다."
