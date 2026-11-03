import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifySslOffloading } from './01_INT-CON-051';

const TC_TITLE = 'INT-CON-051 | SSL 인증서 등록에 따른 로드밸런서 통신 동작 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifySslOffloading(page, testInfo);
  });
});
