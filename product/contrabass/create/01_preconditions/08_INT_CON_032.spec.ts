import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createRouterWithInterfaces } from './08_INT_CON_032';

test('INT_CON_032: 라우터 생성 및 DHCP/STATIC 인터페이스 연결', async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep('INT_CON_032 | 라우터 생성 및 DHCP/STATIC 인터페이스 연결', async () => {
    await createRouterWithInterfaces(page, testInfo);
  });
});
