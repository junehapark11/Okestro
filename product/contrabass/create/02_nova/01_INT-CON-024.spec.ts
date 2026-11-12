import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { isIndividualCloneRun, requestInstanceClone, verifyInstanceCloneNow } from './01_INT-CON-024';

const TC_TITLE = 'INT-CON-024 | 인스턴스 복제 및 복제본 생성 확인';

/*
 * 개별 실행: 복제 요청 후 바로 복제본 ACTIVE까지 확인(TC 결과 기록).
 * 전체·Nova 전체 실행: 복제 요청만 한다. 결과는 Nova 마지막 16_INT-CON-024.spec.ts에서 기록한다(복제 3~4분 동안 다른 TC 진행).
 */
test(TC_TITLE, async ({ page }, testInfo) => {
  if (isIndividualCloneRun()) {
    test.setTimeout(25 * 60_000);
    await runStep(TC_TITLE, async () => {
      await verifyInstanceCloneNow(page, testInfo);
    });
    return;
  }
  test.setTimeout(10 * 60_000);
  await requestInstanceClone(page, testInfo, 3);
});
