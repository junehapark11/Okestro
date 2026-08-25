[utils.ts]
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
