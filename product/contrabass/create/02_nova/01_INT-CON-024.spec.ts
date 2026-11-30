import { test } from '../../fixtures';
import { requestInstanceClone, runInstanceCloneTc, isIndividualCloneRun } from './01_INT-CON-024';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-024 | 인스턴스 복제 및 복제본 생성 확인';

/*
 * 개별 실행: 복제 요청 후 바로 복제본 ACTIVE까지 확인(TC 결과 기록).
 * 전체·Nova 전체 실행: 복제 요청만 한다. TC 판정은 Nova 마지막 16_INT-CON-024.spec.ts가 한다(복제 3~4분 동안 다른 TC 진행).
 * 주의: 결과 집계(plannedStepsFromSpec)는 spec 파일에 적힌 TC 단계 호출을 "실행 예정"으로 보고,
 * 실행되지 않으면 BLOCK으로 남긴다. 전체 실행에서 건너뛰는 개별용 TC 단계는 그래서 .ts(runInstanceCloneTc) 안에 둔다.
 */
test(TC_TITLE, async ({ page }, testInfo) => {
  assertDhcpInstanceUsable();
  if (isIndividualCloneRun()) {
    test.setTimeout(35 * 60_000);
    await runInstanceCloneTc(page, testInfo, TC_TITLE);
    return;
  }
  test.setTimeout(10 * 60_000);
  await requestInstanceClone(page, testInfo, 4);
});
