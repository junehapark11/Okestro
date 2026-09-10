import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { attachNovaInterface } from './07_INT_CON_022';

const TC_TITLE = 'INT_CON_022 | 인스턴스 보조 네트워크 인터페이스 연결 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await attachNovaInterface(page, testInfo);
  });
});
