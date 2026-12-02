import {
  expect,
  type Page,
  type TestInfo,
} from '@playwright/test';

import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { waitForContrabassListReady, waitForContrabassReady } from '../../ui/screen';
import { findTableRow, openRowAction } from '../../ui/table';
import {
  clickListCreate,
  fillPlaceholder,
  pageCreateSurface,
  selectByLabel,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';

async function checkRadioByText(page: Page, label: RegExp): Promise<void> {
  const semanticRadio = page.getByRole('radio', { name: label }).first();
  if (await semanticRadio.isVisible().catch(() => false)) {
    await semanticRadio.check();
    await expect(semanticRadio).toBeChecked();
    return;
  }

  // 3.0.5 호환: accessible name이 없는 Ant radio는 표시 문구로 wrapper를 찾는다.
  const wrapper = page.locator('.ant-radio-wrapper').filter({ hasText: label }).first();
  await expect(wrapper).toBeVisible({ timeout: 10_000 });
  const input = wrapper.locator('input[type="radio"]').first();
  if (await input.isVisible().catch(() => false)) await input.check({ force: true });
  else await wrapper.click();
  await expect.poll(async () => (
    wrapper.locator('.ant-radio-checked, input:checked').count()
  ), {
    timeout: 5_000,
    message: `${String(label)} 라디오가 선택되지 않았습니다.`,
  }).toBeGreaterThan(0);
}

export async function createSecurityGroupWithIngress(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const targetProject = TEST_ENV.projectName;
  const targetSgName = generateResourceName('sg');
  await step(1, 4, '보안 그룹 메뉴 진입', async () => {
    await openMenuGroup(page, 'VPC');
    await clickMenuItem(page, '보안 그룹');
    await waitForContrabassReady(page, targetProject);
    await waitForContrabassListReady(page);
  });
  let form = page.locator('body');
  await step(2, 4, '보안 그룹 생성 폼 입력', async () => {
    await clickListCreate(page);
    form = await waitForCreateSurface(page, /보안 그룹 생성|Create Security Group/);
    await fillPlaceholder(form, /이름을 입력해 주세요/, targetSgName);
    await form.getByPlaceholder(/설명을 입력해 주세요/).fill('BQA Test Security Group');
    // 프로젝트는 화면이 현재 프로젝트로 늦게 채운다. 비어 있을 때 생성을 누르면 필수값 검증에 막혀 요청이 나가지 않는다.
    const projectValue = form
      .locator('.ant-form-item, .form-item')
      .filter({ hasText: /프로젝트|Project/ })
      .first()
      .locator('.ant-select-selection-item');
    await expect(projectValue, `프로젝트 항목에 ${targetProject}가 30초 안에 채워지지 않았습니다.`)
      .toHaveText(targetProject, { timeout: 30_000 });
    await captureStep(page, testInfo, 'security_group_filled_form');
    detail({ name: targetSgName, project: targetProject });
  });
  await step(3, 4, '보안 그룹 생성', async () => {
    await submitCreateForm(
      page,
      form,
      (url, method) => method === 'POST' && /\/network\/security-groups(?:\?|$)/.test(url),
      `보안 그룹 ${targetSgName} 생성`,
    );
    saveIdsEnv(IDS_KEYS.SG_NAME, targetSgName);
    createdResource(IDS_KEYS.SG_NAME, targetSgName);
  });

  await step(4, 4, '모든 포트 Ingress 규칙 생성', async () => {
  const row = await findTableRow(page, targetSgName);
  await openRowAction(page, row, /보안 규칙 관리/);
  await page.waitForURL(url => url.pathname.includes('/rule-create'), { timeout: 15_000 });

  await selectByLabel(page, /프로토콜|Protocol/, /^Any$/i);
  await selectByLabel(page, /경로|Direction/, /^Ingress$/i);
  await checkRadioByText(page, /모든 포트|All Ports/);
  await checkRadioByText(page, /^CIDR/i);
  const ipInput = page.getByPlaceholder(/원격|CIDR|IP/).last();
  await expect(ipInput).toBeVisible({ timeout: 10_000 });
  await ipInput.fill('0.0.0.0/0');
  await captureStep(page, testInfo, 'security_group_rule_filled');
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/security-group-rules(?:\?|$)/.test(url),
    `보안 그룹 ${targetSgName} 규칙 생성`,
  );
  await page.waitForURL(url => (
    url.pathname.startsWith('/contrabass/network/security-group/')
    && !url.pathname.includes('/rule-create')
  ), { timeout: 25_000 });
  const ruleRow = page.locator('tr')
    .filter({ hasText: /Ingress|수신/i })
    .filter({ hasText: '0.0.0.0/0' })
    .first();
  await expect(ruleRow).toBeVisible();
  await captureStep(page, testInfo, 'INT-CON-013-success');
  });
}
