import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createRouterWithInterfaces } from './08_INT_CON_032';

const TC_TITLE = 'INT_CON_032 | 라우터 생성 및 DHCP/STATIC 인터페이스 연결';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createRouterWithInterfaces(page, testInfo);
  });
});
