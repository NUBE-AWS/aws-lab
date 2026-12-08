# 부하 시험 (#240)

이 폴더는 HPA와 Karpenter가 부하에 따라 Pod와 노드를 늘리고 줄이는지 확인하는 시험 매니페스트를 담고 있습니다. 시험 대상은 클러스터 안의 echo 서비스(agnhost netexec)이고, 부하는 클러스터 안에서 k6 Job이 만듭니다. 외부 입구(ALB, Cognito)는 거치지 않습니다.

## 파일

`00-namespace.yaml`은 `load-test` 네임스페이스를 만들고, 다른 업무 네임스페이스와 같은 보안 등급(`restricted`)과 Pod Security 표준을 붙입니다. 기본 차단 위에 k6에서 echo 8080 포트로 가는 통신만 허용합니다.

`10-echo.yaml`은 echo Deployment, Service, HPA(CPU 50%, 1~10개)를 만듭니다. echo는 `apps` 노드 풀에만 올라갑니다.

`20-node-scale.yaml`은 노드 확장을 따로 보기 위한 `node-filler`입니다. CPU 1개를 요청하는 pause Pod이며 처음에는 0개입니다. 개수를 늘리면 기존 노드에 자리가 없어 Karpenter가 새 노드를 만듭니다.

`30-k6.yaml`은 k6 스크립트와 Job입니다. 1분 동안 100 VU까지 올리고 4분 유지한 뒤 1분 동안 내립니다. 기준은 p95 500ms 미만, 실패율 1% 미만입니다.

## 적용 방법

이미지 주소의 `${ECR}`는 계정 ID가 들어가므로 파일에 적지 않았습니다. 적용할 때 클러스터에서 쓰는 ECR 주소로 바꿔 넣습니다.

```bash
export ECR=$(kubectl get deploy -n netbox netbox -o jsonpath='{.spec.template.spec.containers[0].image}' | cut -d/ -f1)
for f in 00-namespace.yaml 10-echo.yaml 20-node-scale.yaml; do
  sed "s#\${ECR}#$ECR#g" "$f" | kubectl apply -f -
done
```

노드 확장은 `kubectl scale deploy node-filler -n load-test --replicas=3`으로 보고, 0으로 되돌려 회수를 봅니다. 부하는 `30-k6.yaml`을 같은 방법으로 적용하고 `kubectl logs -n load-test job/k6 -f`로 결과를 봅니다. 진행 중에는 `kubectl get hpa -n load-test -w`와 `kubectl get nodeclaims -w`로 확장을 지켜봅니다.

시험이 끝나면 `kubectl delete ns load-test`로 모두 지웁니다. 빈 노드는 Karpenter가 1~2분 안에 회수합니다.
