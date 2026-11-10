import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { openRowAction } from '../../ui/table';
import {
  clickListCreate,
  fillNumberByLabel,
  fillPlaceholder,
  numberInputByLabel,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';

export async function ensureProjectQuotaUnlimited(
  page: Page,
  projectName: string,
  testInfo: TestInfo,
): Promise<void> {
  await step(1, 4, '프로젝트 목록 진입', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.project);
    detail({ project: projectName });
  });

  let projectRow = page.locator('tbody tr').filter({
    has: page.getByText(projectName, { exact: true }),
  }).first();
  let exists = false;

  await step(2, 4, '프로젝트 확인 또는 생성', async () => {
  await page.getByPlaceholder(/항목 이름|Please enter|입력/).first().fill(projectName);
  await page.keyboard.press('Enter');
  await waitForContrabassListReady(page);
  exists = await projectRow.count() > 0;

  if (!exists) {
    await clickListCreate(page);
    const surface = await waitForCreateSurface(page, /프로젝트 생성|Create Project/);
    await fillPlaceholder(surface, /이름을 입력해 주세요/, projectName);
    await submitCreateForm(
      page,
      surface,
      (url, method) => method === 'POST' && /\/identity\/projects(?:\?|$)/.test(url),
      '프로젝트 생성',
    );
    await page.waitForURL(
      url => url.pathname.replace(/\/$/, '') === CONTRABASS_MENU.project.pathPrefix,
      { timeout: 25_000 },
    );
    await waitForContrabassListReady(page);
    await page.getByPlaceholder(/항목 이름|Please enter|입력/).first().fill(projectName);
    await page.keyboard.press('Enter');
    await waitForContrabassListReady(page);
    projectRow = page.locator('tbody tr').filter({
      has: page.getByText(projectName, { exact: true }),
    }).first();
    exists = await projectRow.count() > 0;
    if (exists) resource('CREATED', 'project', projectName);
  }
  });

  if (!exists) {
    throw new Error(`대상 프로젝트 "${projectName}"를 찾거나 만들지 못했습니다.`);
  }

  const openQuota = async (row: Locator) => {
    await openRowAction(page, row, /쿼터 수정|Edit Quota/);
    await page.waitForURL(url => url.pathname.includes('/quota/') && url.pathname.includes('/edit'), {
      timeout: 25_000,
    });
  };

  await step(3, 4, '프로젝트 쿼터 무제한 수정', async () => {
  await openQuota(projectRow);
  await fillNumberByLabel(page, /^인스턴스\s*\*?$/, '인스턴스를 입력해 주세요.', '-1');
  await fillNumberByLabel(page, /^(vCPU|가상 CPU)\s*\*?$/, 'vCPU를 입력해 주세요.', '-1');
  await fillNumberByLabel(page, /^RAM\s*\*?$/, 'RAM를 입력해 주세요.', '-1');
  await fillNumberByLabel(page, /^볼륨\s*\*?$/, '볼륨을 입력해 주세요.', '-1');

  const quotaResponsePromise = page.waitForResponse(response => (
    response.request().method() === 'PUT'
    && /\/identity\/projects\/[^/]+\/quota(?:\?|$)/.test(response.url())
  ));
  await page.getByRole('button', { name: /수정|Edit/ }).click();
  await assertContrabassResponse(await quotaResponsePromise, '프로젝트 쿼터 수정');
  await page.waitForURL(url => url.pathname === '/contrabass/management/project', {
    timeout: 25_000,
  });
  });

  await step(4, 4, '쿼터 값 확인', async () => {
  await page.getByPlaceholder(/항목 이름|Please enter/).first().fill(projectName);
  await page.keyboard.press('Enter');
  await waitForContrabassListReady(page);
  const verifyRow = page.locator('tbody tr').filter({
    has: page.getByText(projectName, { exact: true }),
  }).first();
  await openQuota(verifyRow);
  await expect(await numberInputByLabel(page, /^인스턴스\s*\*?$/, '인스턴스를 입력해 주세요.')).toHaveValue('-1');
  await expect(await numberInputByLabel(page, /^(vCPU|가상 CPU)\s*\*?$/, 'vCPU를 입력해 주세요.')).toHaveValue('-1');
  await expect(await numberInputByLabel(page, /^RAM\s*\*?$/, 'RAM를 입력해 주세요.')).toHaveValue('-1');
  await expect(await numberInputByLabel(page, /^볼륨\s*\*?$/, '볼륨을 입력해 주세요.')).toHaveValue('-1');
  await captureStep(page, testInfo, 'INT-CON-001-success');
  });
}
