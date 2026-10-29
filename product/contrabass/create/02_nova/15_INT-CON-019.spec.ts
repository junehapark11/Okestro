import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyInstanceWebConsoleAccess } from './15_INT-CON-019';

const TC_TITLE = 'INT-CON-019 | 인스턴스 웹콘솔 접근 확인';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyInstanceWebConsoleAccess(page, context, testInfo);
  });
});
