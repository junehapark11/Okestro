import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
} from '../../support/env';
import {
  CONTRABASS_MENU,
  clickListCreate,
  fillNumberByLabel,
  fillPlaceholder,
  findTableRow,
  openContrabassMenuList,
  pageCreateSurface,
  submitCreateForm,
  waitForCreateSurface,
} from '../../utils';

async function createFlavor(
  page: Page,
  name: string,
  vcpus: string,
  ram: string,
): Promise<void> {
  await clickListCreate(page);
  const surface = await waitForCreateSurface(page, /인스턴스 유형 생성|Create Flavor|Flavor/i);
  await fillPlaceholder(surface, /이름을 입력해 주세요|이름/, name);
  await fillNumberByLabel(page, /^vCPU|가상 CPU/, 'vCPU를 입력해 주세요.', vcpus);
  await fillNumberByLabel(page, /^vMemory|가상 메모리/, 'vMemory를 입력해 주세요.', ram);
  await fillNumberByLabel(page, /^루트 디스크/, '루트 디스크를 입력해 주세요.', '0');
  await fillNumberByLabel(page, /^임시 디스크/, '임시 디스크를 입력해 주세요.', '0');
  for (const label of [/권한|Permission/, /GPU/]) {
    const item = page.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
    const toggle = item.getByRole('switch').first();
    if (await toggle.isVisible().catch(() => false)
      && await toggle.isEnabled()
      && await toggle.getAttribute('aria-checked') === 'true') {
      await toggle.click();
    }
  }
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/compute\/flavors(?:\?|$)/.test(url),
    `Flavor ${name} 생성`,
  );
  await page.waitForURL(url => url.pathname === CONTRABASS_MENU.flavor.pathPrefix, {
    timeout: 25_000,
  });
  await findTableRow(page, name);
}

export async function createInstanceTypes(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.flavor);
  const basic = generateResourceName('flv');
  const mig = generateResourceName('flv-mig');
  const nonstop = generateResourceName('flv-ns');
  await createFlavor(page, basic, '4', '4');
  saveIdsEnv(IDS_KEYS.FLAVOR_NAME, basic);
  await createFlavor(page, mig, '12', '12');
  saveIdsEnv(IDS_KEYS.MIG_FLAVOR_NAME, mig);
  saveIdsEnv(IDS_KEYS.RESIZE_FLAVOR_NAME, mig);
  await createFlavor(page, nonstop, '8', '8');
  saveIdsEnv(IDS_KEYS.NONSTOP_FLAVOR_NAME, nonstop);
  await captureStep(page, testInfo, 'INT_CON_005-success');
}
