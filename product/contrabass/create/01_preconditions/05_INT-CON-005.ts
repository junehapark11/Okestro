import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
} from '../../support/env';
import { assertContrabassResponse } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import {
  clickListCreate,
  fillNumberByLabel,
  fillPlaceholder,
  pageCreateSurface,
  selectDropdownOption,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';

const BASIC_FLAVOR_QOS = [
  { key: '네트워크 Inbound 평균 대역폭', value: '2048', unit: 'KBps' },
  { key: '네트워크 Inbound 최대 (대역폭|허용량)', value: '4096', unit: 'KB' },
  { key: '네트워크 Inbound 피크 대역폭', value: '8192', unit: 'KBps' },
  { key: '네트워크 Outbound 평균 대역폭', value: '4096', unit: 'KBps' },
  { key: '네트워크 Outbound 최대 (대역폭|허용량)', value: '2048', unit: 'KB' },
  { key: '네트워크 Outbound 피크 대역폭', value: '8192', unit: 'KBps' },
] as const;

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

async function addQosField(surface: Locator): Promise<void> {
  const button = surface.getByRole('button', { name: /필드 추가|Add Field/i }).first();
  if (await button.isVisible().catch(() => false)) {
    await button.click();
    return;
  }
  const link = surface.getByRole('link', { name: /필드 추가|Add Field/i }).first();
  if (await link.isVisible().catch(() => false)) {
    await link.click();
    return;
  }
  await surface.getByText(/필드 추가|Add Field/i).first().click();
}

async function addBasicFlavorQos(page: Page, flavorName: string): Promise<void> {
  const row = await findTableRow(page, flavorName);
  await row.getByRole('link', { name: flavorName, exact: true }).first().click();

  const qosTab = page.getByRole('tab', { name: /^QoS$/i }).first();
  if (await qosTab.isVisible().catch(() => false)) {
    await qosTab.click();
  } else {
    await page.getByText(/^QoS$/).first().click();
  }
  const manage = page.getByRole('button', { name: /QoS\s*관리/ }).first();
  await expect(manage, 'QoS 관리').toBeVisible({ timeout: 15_000 });
  await manage.click();

  const dialog = page.getByRole('dialog').filter({ hasText: /필드 추가|QoS/ }).last();
  await expect(page.getByText(/필드 추가/).first()).toBeVisible({ timeout: 15_000 });
  const surface = await dialog.isVisible().catch(() => false)
    ? dialog
    : page.locator('#okestro-contrabass, main').last();

  for (let index = 0; index < 5; index += 1) {
    await addQosField(surface);
  }
  const rows = surface.locator('tbody tr:has(.ant-select)');
  while (await rows.count() < BASIC_FLAVOR_QOS.length) {
    await addQosField(surface);
  }
  await expect(rows).toHaveCount(BASIC_FLAVOR_QOS.length);

  for (let index = 0; index < BASIC_FLAVOR_QOS.length; index += 1) {
    const field = BASIC_FLAVOR_QOS[index];
    const qosRow = rows.nth(index);
    const selects = qosRow.locator('.ant-select');
    await selectDropdownOption(selects.nth(0), /^네트워크$/);
    await selectDropdownOption(selects.nth(1), new RegExp(`^${field.key}$`));
    if (await selects.count() >= 3) {
      await selectDropdownOption(selects.nth(2), new RegExp(`^${field.unit}$`));
    }
    const spinButton = qosRow.getByRole('spinbutton').first();
    const valueInput = await spinButton.isVisible().catch(() => false)
      ? spinButton
      : qosRow.locator('.ant-input-number input, input').last();
    await valueInput.fill(field.value);
  }

  const save = surface.getByRole('button', { name: /^(저장|확인|적용|Save)$/ }).last();
  await expect(save).toBeEnabled({ timeout: 10_000 });
  const responsePromise = page.waitForResponse(response => {
    const method = response.request().method();
    return ['POST', 'PUT', 'PATCH'].includes(method)
      && /\/compute\/flavors\/[^/]+/.test(new URL(response.url()).pathname);
  }, { timeout: 30_000 });
  await save.click();
  await assertContrabassResponse(await responsePromise, `${flavorName} QoS 저장`);
}

export async function createInstanceTypes(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const basic = generateResourceName('flv');
  const mig = generateResourceName('flv-mig');
  const nonstop = generateResourceName('flv-ns');
  await step(1, 4, '기본 플레이버 생성', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.flavor);
    await createFlavor(page, basic, '4', '4');
    saveIdsEnv(IDS_KEYS.FLAVOR_NAME, basic);
    createdResource(IDS_KEYS.FLAVOR_NAME, basic);
    detail({ name: basic, vcpu: 4, ram: 4 });
  });
  await step(2, 4, '기본 플레이버 QoS 설정', async () => {
    await addBasicFlavorQos(page, basic);
  });
  await step(3, 4, '마이그레이션 플레이버 생성', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.flavor);
    await createFlavor(page, mig, '12', '12');
    saveIdsEnv(IDS_KEYS.MIG_FLAVOR_NAME, mig);
    saveIdsEnv(IDS_KEYS.RESIZE_FLAVOR_NAME, mig);
    createdResource(IDS_KEYS.MIG_FLAVOR_NAME, mig);
    detail({ name: mig, vcpu: 12, ram: 12 });
  });
  await step(4, 4, '논스톱 플레이버 생성', async () => {
    await createFlavor(page, nonstop, '8', '8');
    saveIdsEnv(IDS_KEYS.NONSTOP_FLAVOR_NAME, nonstop);
    createdResource(IDS_KEYS.NONSTOP_FLAVOR_NAME, nonstop);
    detail({ name: nonstop, vcpu: 8, ram: 8 });
    await captureStep(page, testInfo, 'INT-CON-005-success');
  });
}
