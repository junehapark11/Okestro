Viola 시나리오는 `s1/`, `s2/`, `s4/`에 있고, 공통 함수는 `viola-common/`에 둡니다.

```
product/viola/
  README.md
  viola-common/
    utils.ts      시나리오 공통 함수
    s4-s5.ts      s4/s5에서 쓰는 함수
  s1/s1.spec.ts, s1.ts
  s2/s2.spec.ts
  s4/s4.spec.ts
```

[viola-common/utils.ts]
1. getNamespace - `.env`의 NAMESPACE 값을 읽음
2. toNamePattern - 이름에 `*`가 있으면 정규식으로 변환
3. namespaceTableRows - NAMESPACE(및 이름)에 맞는 테이블 행 반환
4. expectTableNameCount - 이름(선택: 상태)에 맞는 행이 있는지, 또는 개수가 맞는지 확인
5. tableRowsByName - 이름 패턴에 맞는 테이블 행 반환
6. expectVolumeBound - PV/PVC 목록에서 이름 패턴 행이 모두 Bound인지 확인
7. parsePaginationTotal - 페이지네이션 텍스트에서 전체 수 읽기
8. expectStatusCountMatchesTotal - 상태 행 수가 페이지네이션 전체 수와 같은지 확인
9. confirmDeleteSelection - 삭제 확인 팝업에서 체크 후 삭제
10. deleteTopTableRows - 테이블 위쪽 N개 행을 선택하고 삭제
11. deleteTableRowsByNamespace - NAMESPACE(선택: 이름) 행을 모두 선택하고 삭제
12. openTopPodByNamespace - NAMESPACE의 맨 위 파드 상세 화면으로 이동
13. downloadPodLog - 로그 탭에서 컨테이너 로그를 다운로드해 report에 저장
14. ensurePodTerminalReady - 파드 터미널 탭이 준비될 때까지 대기
15. waitForTerminalIdle - 터미널 출력이 더 이상 변하지 않을 때까지 대기
16. runPodTerminalCommand - 파드 터미널에서 명령 실행 (선택: 출력 대기)
17. scrollPodTerminalToTop - 터미널 스크롤을 맨 위로 올림
18. scrollYamlEditor - YAML 탭의 에디터를 픽셀 단위로 내림 (기본 680)

[viola-common/s4-s5.ts]
1. expectHpaScaleStatusTrue - HPA 상태 정보에서 AbleToScale, ScalingActive가 TRUE인지 확인
2. expectRecommendationProvidedTrue - VPA 상태 정보에서 RecommendationProvided가 TRUE인지 확인
3. clickTableNameWithCpu - 이름에 맞는 행 중 CPU가 0이 아닌 파드를 클릭 (여러 개면 CPU가 가장 큰 행)
4. getClusterName - `.env`의 CLUSTER_NAME 값을 읽음
5. selectDashboardClusterOrScroll - 대시보드에서 지정한 탭(기본값: `.env`의 CLUSTER_NAME)이 선택돼 있는지 확인하고, 아니면 선택 / 맞으면 화면을 한 번 내림
6. openNotification - 사이드바 알림 메뉴를 클릭하고 알림 팝오버가 열릴 때까지 기다림
7. editDeploymentReplicas - 디플로이먼트 상세에서 수정 후 YAML replicas를 바꾸고 유효성 검사·저장

[s1/s1.ts]
1. getMinioConfig - MinIO URL/계정/버킷 설정을 읽음
2. dismissMinioLicense - MinIO 라이선스 안내를 닫음
3. openMinioWeb - MinIO 웹에 로그인
4. createResourceQuota - YAML로 ResourceQuota 생성
5. openMinioBucket - MinIO 버킷을 염
6. openMinioFolder - MinIO 폴더를 염
