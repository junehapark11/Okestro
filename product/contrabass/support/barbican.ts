import { expect, type Locator, type Page } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { createPrivateKey, createPublicKey, X509Certificate } from 'node:crypto';
import { accessSync, constants as fileConstants } from 'node:fs';
import { resolve } from 'node:path';

import { getIdsEnv, IDS_KEYS, saveIdsEnv, TEST_ENV } from './env';
import { resource } from '../../../common/logging/contrabass-run-log';
import { switchContrabassProject } from './project';
import { assertContrabassResponse, waitForContrabassReady, waitForContrabassListReady } from '../ui/screen';
import { CONTRABASS_MENU, clickListRefresh, isContrabassListPath, openContrabassMenuList } from '../ui/menu';
import { findTableRow } from '../ui/table';
import { clickListCreate, selectDropdownOption } from '../ui/form';

// 인증서 업로드: CONT-09_08_02 / 3.0.5 API p.508-509.
// 생성·수정·삭제는 UI로 수행하고 애플리케이션이 보낸 요청의 응답만 확인한다.
function sslFormItem(root: Page | Locator, label: RegExp): Locator {
  return root.locator('.form-item > .item-label').filter({ hasText: label }).first().locator('..');
}

async function nextSslCreateStep(page: Page): Promise<void> {
  const next = page.getByRole('button', { name: '다음', exact: true });
  await expect(next).toBeVisible({ timeout: 15_000 });
  await expect(next).toBeEnabled();
  await next.click();
}

async function setSslSwitchByText(page: Page, label: RegExp, enabled: boolean): Promise<void> {
  const direct = page.getByRole('switch', { name: label }).first();
  const control = await direct.isVisible().catch(() => false)
    ? direct : sslFormItem(page, label).getByRole('switch').first();
  await expect(control).toBeVisible({ timeout: 15_000 });
  if ((await control.getAttribute('aria-checked') === 'true') !== enabled) await control.click();
  await expect(control).toHaveAttribute('aria-checked', String(enabled));
}

export type SslCertificateFile = {
  filePath: string;
  expiresAt: Date;
  fingerprint: string;
};

/** 비밀번호 없는 PKCS#12의 인증서·개인키 일치와 실제 유효기간을 확인한다. */
export function readSslCertificateFile(filePath: string): SslCertificateFile {
  const absolutePath = resolve(filePath);
  accessSync(absolutePath, fileConstants.R_OK);
  if (!/\.(pfx|p12)$/i.test(absolutePath)) {
    throw new Error('SSL 인증서 파일은 .pfx 또는 .p12 형식이어야 합니다.');
  }
  let pem: string;
  try {
    pem = execFileSync('openssl', [
      'pkcs12', '-in', absolutePath, '-passin', 'pass:', '-nodes',
    ], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  } catch {
    throw new Error('PKCS#12 파일을 열지 못했습니다. OpenSSL 설치와 암호 없는 인증서 파일을 확인하세요.');
  }
  const certificatePem = pem.match(/-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/)?.[0];
  if (!certificatePem) throw new Error('PKCS#12 파일에 인증서가 없습니다.');
  const certificate = new X509Certificate(certificatePem);
  const certificateKey = certificate.publicKey.export({ type: 'spki', format: 'der' });
  const privateKeyPublic = createPublicKey(createPrivateKey(pem)).export({ type: 'spki', format: 'der' });
  if (!certificateKey.equals(privateKeyPublic)) {
    throw new Error('SSL 인증서와 개인키가 일치하지 않습니다.');
  }
  const expiresAt = new Date(certificate.validTo);
  if (Date.now() < Date.parse(certificate.validFrom) || Date.now() >= expiresAt.getTime()) {
    throw new Error('SSL 인증서가 아직 유효하지 않거나 이미 만료되었습니다.');
  }
  if (!certificate.checkHost('lb-test.local')) {
    throw new Error('SSL 통신 검증용 인증서에 lb-test.local 호스트 이름이 없습니다.');
  }
  return { filePath: absolutePath, expiresAt, fingerprint: certificate.fingerprint256.replaceAll(':', '') };
}

/** 읽기 전용 날짜 입력은 DOM 속성을 바꾸지 않고 달력과 시·분·초를 클릭한다. */
async function selectSslExpiration(page: Page, input: Locator, date: Date): Promise<string> {
  const pad = (value: number) => String(value).padStart(2, '0');
  const day = `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
  const expiration = `${day} ${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
  if (await input.isEditable()) {
    await input.fill(expiration);
    await input.press('Enter');
    await input.press('Tab');
  } else {
    await input.click();
    const picker = page.locator('.ant-picker-dropdown:visible');
    await expect(picker).toBeVisible();
    for (let attempt = 0; attempt < 120; attempt += 1) {
      const year = Number((await picker.getByRole('button', { name: /^\d{4}년$/ }).innerText()).replace(/\D/g, ''));
      const month = Number((await picker.getByRole('button', { name: /^\d{1,2}월$/ }).innerText()).replace(/\D/g, ''));
      const distance = (date.getFullYear() - year) * 12 + date.getMonth() + 1 - month;
      if (!distance) break;
      await picker.getByRole('button', { name: distance > 0 ? 'keyboard_arrow_right' : 'keyboard_arrow_left', exact: true }).click();
    }
    await picker.getByTitle(day, { exact: true }).click();
    const columns = picker.locator('.ant-picker-time-panel-column');
    for (const [index, value] of [date.getHours(), date.getMinutes(), date.getSeconds()].entries()) {
      await columns.nth(index).getByRole('listitem').filter({ hasText: new RegExp(`^${pad(value)}$`) }).click();
    }
    await picker.getByRole('button', { name: '확인', exact: true }).click();
  }
  await expect(input).toHaveValue(expiration);
  return expiration;
}

/** CONT-09_08_02: 관리 메뉴에서 프로젝트와 실제 만료일시를 지정해 PKCS#12를 등록한다. */
export async function registerSslCertificate(
  page: Page,
  name: string,
  certificate: SslCertificateFile,
): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.sslCertificate);
  await page.getByRole('button', { name: /등록/ }).first().click();
  const modal = page.getByRole('dialog', { name: 'SSL 인증서 등록', exact: true });
  await expect(modal).toBeVisible();
  await modal.getByRole('textbox', { name: '이름을 입력해 주세요.', exact: true }).fill(name);
  const projectSelector = modal.getByRole('combobox');
  if (await projectSelector.count() && await projectSelector.isEnabled()) {
    await projectSelector.press('ArrowDown');
    const projectOption = page.getByRole('option', { name: TEST_ENV.projectName, exact: true });
    const project = await projectOption.isVisible().catch(() => false)
      ? projectOption
      : page.locator('.ant-select-dropdown:visible').getByText(TEST_ENV.projectName, { exact: true }).filter({ visible: true }).first();
    await project.click();
  } else {
    await expect(modal.getByText(TEST_ENV.projectName, { exact: true })).toBeVisible();
  }
  // 선택 후 title에 날짜가 들어가 accessible name이 바뀌므로 placeholder로 유지한다.
  const expirationInput = modal.getByPlaceholder(/만료 일시/);
  const upload = modal.getByRole('radio', { name: '파일 업로드', exact: true });
  await upload.check();
  await expect(upload).toBeChecked();
  await modal.locator('input[type="file"]').setInputFiles(certificate.filePath);
  // 파일 선택이 폼의 만료일시를 갱신할 수 있으므로 파일을 먼저 첨부하고 마지막에 확정한다.
  const expiration = await selectSslExpiration(page, expirationInput, certificate.expiresAt);
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && new URL(response.url()).pathname.endsWith('/key-manager/secret/file')
  ), { timeout: 60_000 });
  void responsePromise.catch(() => undefined);
  // 기획서는 '등록', 검증한 배포 화면은 '확인'으로 표시한다.
  await modal.getByRole('button', { name: /^(등록|확인)$/ }).click();
  const response = await responsePromise;
  await assertContrabassResponse(response, 'SSL 인증서 등록');
  saveIdsEnv(IDS_KEYS.BARBICAN_CERTIFICATE_NAME, name);
  const names = new Set((getIdsEnv('PW_BARBICAN_CERTIFICATE_NAMES') ?? '').split(',').filter(Boolean));
  names.add(name);
  saveIdsEnv('PW_BARBICAN_CERTIFICATE_NAMES', [...names].join(','));
  resource('CREATED', 'ssl_certificate', name);
  await expect(modal).toBeHidden({ timeout: 30_000 });
  const row = await findTableRow(page, name);
  await expect(row.getByText('ACTIVE', { exact: true })).toBeVisible({ timeout: 30_000 });
  const dates = (await row.innerText()).match(/\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}/g);
  const storedExpiration = dates?.at(-1);
  if (!storedExpiration) throw new Error('SSL 인증서 목록에서 만료일시를 읽지 못했습니다.');
  const difference = Math.abs(new Date(storedExpiration.replace(' ', 'T')).getTime() - certificate.expiresAt.getTime());
  expect(difference, `SSL 만료일시: 입력 ${expiration}, 저장 ${storedExpiration}`).toBeLessThanOrEqual(1_000);
  if (difference) console.warn(`SSL 만료일시 정밀도 차이: 입력 ${expiration}, 저장 ${storedExpiration} (1초 이내). 인증서 자체 유효기간과 지문은 별도로 검증합니다.`);
}

export type SslLoadBalancerOptions = {
  name: string;
  certificateName: string;
  networkName: string;
  subnetName: string;
  memberNames: readonly [string, string];
};

async function selectLoadBalancerOption(page: Page, label: RegExp, value: string): Promise<void> {
  const field = sslFormItem(page, label);
  const selector = field.locator('.ant-select').first();
  if (await selector.getByRole('combobox').isDisabled().catch(() => false)) {
    await expect(selector.locator('.ant-select-selection-item')).toHaveText(value);
    return;
  }
  await selectDropdownOption(selector, new RegExp(`^${value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`));
}

async function fillLoadBalancerNumber(page: Page, label: RegExp, value: string): Promise<void> {
  const field = sslFormItem(page, label);
  const spin = field.getByRole('spinbutton').first();
  const input = await spin.isVisible().catch(() => false) ? spin : field.getByRole('textbox').first();
  await input.fill(value);
  await input.press('Tab');
  await expect(input).toHaveValue(value);
}

/** 풀 멤버 인스턴스의 지정 세그먼트 NIC만 추가한다. 인스턴스/포트는 새로 만들지 않는다. */
async function addSslPoolMember(page: Page, instanceName: string, networkName: string): Promise<void> {
  const members = sslFormItem(page, /^풀 멤버\s*\*?$/);
  const row = members.getByRole('row').filter({ has: page.getByText(instanceName, { exact: true }) });
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (await row.isVisible().catch(() => false)) break;
    const next = members.getByRole('button', { name: 'keyboard_arrow_right', exact: true }).last();
    if (!await next.isVisible().catch(() => false) || !await next.isEnabled()) break;
    await next.click();
    await waitForContrabassListReady(page);
  }
  await expect(row, `SSL 전용 풀 멤버 ${instanceName}`).toHaveCount(1);
  const expandByRole = row.getByRole('button', { name: /Expand|펼치기/i }).first();
  const expand = await expandByRole.isVisible().catch(() => false)
    ? expandByRole
    : row.locator('.ant-table-row-expand-icon').first();
  if (await expand.getAttribute('aria-expanded') !== 'true'
    && !(await expand.getAttribute('class') ?? '').includes('expanded')) {
    await expand.click();
  }
  const expanded = row.locator('xpath=following-sibling::tr[1]');
  const nic = expanded.getByRole('row').filter({
    has: page.getByText(networkName, { exact: true }),
  });
  await expect(nic, `${instanceName}의 ${networkName} NIC`).toHaveCount(1);
  const addByRole = nic.getByRole('button', { name: /add|추가|\+/i }).first();
  const addText = nic.getByText('+', { exact: true });
  const add = await addByRole.isVisible().catch(() => false) ? addByRole
    : await addText.isVisible().catch(() => false) ? addText
      : nic.locator('.anticon-plus').first();
  await add.click();
  const modal = page.getByRole('dialog').last();
  if (await modal.isVisible().catch(() => false)) {
    const port = modal.getByPlaceholder('포트 입력', { exact: true });
    if (await port.isVisible().catch(() => false)) await port.fill('80');
    await modal.getByRole('button', { name: /확인|추가/ }).last().click();
  }
  const memberName = page.getByPlaceholder('이름 입력', { exact: true }).last();
  const memberPort = page.getByPlaceholder('포트 입력', { exact: true }).last();
  await memberName.fill(instanceName);
  await memberPort.fill('80');
  await expect(memberName).toHaveValue(instanceName);
  await expect(memberPort).toHaveValue('80');
}

/** 관리 UI에 등록된 인증서를 선택해 TERMINATED_HTTPS → HTTP 로드밸런서를 생성한다. */
export async function createSslLoadBalancer(page: Page, options: SslLoadBalancerOptions): Promise<void> {
  // 소유 프로젝트만 폼에서 고르면 하위 자원 요청의 X-Project-Id는 전체 프로젝트로 남을 수 있다.
  await switchContrabassProject(page, TEST_ENV.projectName);
  await openContrabassMenuList(page, CONTRABASS_MENU.loadBalancer);
  await clickListCreate(page);
  await page.getByRole('textbox', { name: '이름을 입력해 주세요.', exact: true }).fill(options.name);
  await page.getByRole('textbox', { name: '설명을 입력해 주세요.', exact: true }).fill('BQA Test SSL Offloading Load Balancer');
  await selectLoadBalancerOption(page, /할당 프로젝트/, TEST_ENV.projectName);
  const networkField = sslFormItem(page, /^세그먼트/);
  const search = networkField.getByRole('textbox', { name: /항목 이름/ });
  await search.fill(options.networkName);
  await search.press('Enter');
  const network = networkField.getByRole('row').filter({
    has: page.getByText(options.networkName, { exact: true }),
  });
  await expect(network).toHaveCount(1);
  const networkRadio = network.getByRole('radio');
  await networkRadio.check();
  await expect(networkRadio).toBeChecked();
  await selectLoadBalancerOption(page, /^서브넷/, options.subnetName);
  await nextSslCreateStep(page);

  const listenerUsage = sslFormItem(page, /^리스너 사용 여부/).getByRole('radio', { name: '사용', exact: true });
  await listenerUsage.check();
  await expect(listenerUsage).toBeChecked();
  await page.getByRole('textbox', { name: '이름을 입력해 주세요.', exact: true }).fill(`${options.name}-l`);
  await selectLoadBalancerOption(page, /^프로토콜\s*\*?$/, 'TERMINATED_HTTPS');
  const certificates = sslFormItem(page, /^SSL 인증서/);
  const certificateSearch = certificates.getByRole('textbox', { name: /항목 이름/ });
  await certificateSearch.fill(options.certificateName);
  await certificateSearch.press('Enter');
  const certificateRow = certificates.getByRole('row').filter({
    has: page.getByText(options.certificateName, { exact: true }),
  });
  await expect(certificateRow).toHaveCount(1);
  const certificateRadio = certificateRow.getByRole('radio');
  await certificateRadio.check();
  await expect(certificateRadio).toBeChecked();
  await fillLoadBalancerNumber(page, /^프로토콜 포트/, '443');
  await fillLoadBalancerNumber(page, /^연결 제한/, '-1');
  await nextSslCreateStep(page);

  const poolUsage = sslFormItem(page, /^풀 사용 여부/).getByRole('radio', { name: '사용', exact: true });
  await poolUsage.check();
  await expect(poolUsage).toBeChecked();
  await page.getByRole('textbox', { name: '이름을 입력해 주세요.', exact: true }).fill(`${options.name}-p`);
  await selectLoadBalancerOption(page, /^알고리즘/, 'ROUND_ROBIN');
  await selectLoadBalancerOption(page, /^프로토콜\s*\*?$/, 'HTTP');
  await selectLoadBalancerOption(page, /세션 유지 유형|세션 저항 상태/, 'None');
  await setSslSwitchByText(page, /TLS 설정/, false);
  await setSslSwitchByText(page, /관리 상태/, true);
  await nextSslCreateStep(page);

  const memberUsage = sslFormItem(page, /^풀 멤버 사용 여부/).getByRole('radio', { name: '사용', exact: true });
  await memberUsage.check();
  await expect(memberUsage).toBeChecked();
  const threshold = sslFormItem(page, /^임계치 사용 여부/);
  if (await threshold.isVisible().catch(() => false)) {
    const disabled = threshold.getByRole('radio', { name: /사용 안 함|미사용/ });
    await disabled.check();
    await expect(disabled).toBeChecked();
  }
  for (const name of options.memberNames) await addSslPoolMember(page, name, options.networkName);
  await nextSslCreateStep(page);

  const healthUsage = sslFormItem(page, /^헬스 체크 사용 여부/).getByRole('radio', { name: '사용', exact: true });
  await healthUsage.check();
  await expect(healthUsage).toBeChecked();
  await page.getByRole('textbox', { name: '이름을 입력해 주세요.', exact: true }).fill(`${options.name}-h`);
  await selectLoadBalancerOption(page, /^타입|^유형/, 'HTTP');
  await setSslSwitchByText(page, /관리 상태/, true);
  await fillLoadBalancerNumber(page, /^최대 재시도(?!.*다운)|^Max retries$/i, '3');
  await fillLoadBalancerNumber(page, /최대 재시도.*다운|Max retries down/i, '3');
  await fillLoadBalancerNumber(page, /딜레이|지연|Delay/i, '5');
  await fillLoadBalancerNumber(page, /타임아웃|타임 아웃|Timeout/i, '4');
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && new URL(response.url()).pathname.endsWith('/load-balancer/loadbalancers')
  ), { timeout: 60_000 });
  void responsePromise.catch(() => undefined);
  const save = page.getByRole('button', { name: '저장', exact: true });
  await expect(save).toBeEnabled();
  await save.click();
  const response = await responsePromise;
  await assertContrabassResponse(response, 'SSL 로드밸런서 생성');
  saveIdsEnv(IDS_KEYS.BARBICAN_LB_NAME, options.name);
  const projectId = response.request().postDataJSON()?.loadBalancerCreateRequest?.loadbalancer?.projectId;
  expect(typeof projectId, '로드밸런서 소유 프로젝트 ID').toBe('string');
  expect(await response.request().headerValue('x-project-id'), '생성 요청과 소유 프로젝트의 범위가 다릅니다.').toBe(projectId);
  // 저장 요청 성공만으로 생성 화면을 떠나지 않고 애플리케이션의 목록 전환을 기다린다.
  await page.waitForURL(url => isContrabassListPath(url.pathname, CONTRABASS_MENU.loadBalancer.pathPrefix), {
    timeout: 10 * 60_000,
  });
}

/** 현재 LB 목록을 갱신하며 ACTIVE/ONLINE을 기다린 뒤 리스너의 인증서 매핑을 확인한다. */
export async function verifySslLoadBalancer(page: Page, options: SslLoadBalancerOptions): Promise<string> {
  await switchContrabassProject(page, TEST_ENV.projectName);
  await openContrabassMenuList(page, CONTRABASS_MENU.loadBalancer);
  const deadline = Date.now() + 10 * 60_000;
  let vip = '';
  let ready = false;
  while (Date.now() < deadline) {
    const row = await findTableRow(page, options.name);
    const text = await row.innerText();
    if (/\bERROR\b|\bFAILED\b/.test(text)) throw new Error(`SSL 로드밸런서가 오류 상태입니다: ${text}`);
    if (await row.getByText('ACTIVE', { exact: true }).isVisible()
      && await row.getByText('ONLINE', { exact: true }).isVisible()) {
      vip = text.match(/\b(?:\d{1,3}\.){3}\d{1,3}\b/)?.[0] ?? '';
      ready = true;
      break;
    }
    await page.waitForTimeout(30_000);
    if (!await clickListRefresh(page)) {
      await page.reload({ waitUntil: 'domcontentloaded' });
      await waitForContrabassReady(page, TEST_ENV.projectName);
      await waitForContrabassListReady(page);
    }
  }
  if (!ready || !vip) throw new Error('SSL 로드밸런서의 ACTIVE/ONLINE 상태와 VIP를 확인하지 못했습니다.');
  saveIdsEnv(IDS_KEYS.BARBICAN_LB_VIP, vip);
  const row = await findTableRow(page, options.name);
  await row.getByRole('link', { name: options.name, exact: true }).click();
  const listenerTab = page.getByRole('tab', { name: '리스너', exact: true });
  await listenerTab.click();
  const listener = page.getByRole('tabpanel', { name: '리스너', exact: true }).getByRole('row').filter({
    has: page.getByText(`${options.name}-l`, { exact: true }),
  });
  const listenerDeadline = Date.now() + 3 * 60_000;
  while (Date.now() < listenerDeadline) {
    // 탭 클릭 직후에는 비동기 표 렌더링이 끝나지 않았으므로 즉시 isVisible로 판정하지 않는다.
    if (await listener.waitFor({ state: 'visible', timeout: 5_000 }).then(() => true).catch(() => false)) break;
    await page.waitForTimeout(30_000);
    // 상세 주소 새로고침 시 목록으로 복귀하는 화면이 있어, 탭 재진입으로 갱신한다.
    await page.getByRole('tab', { name: '세부 정보', exact: true }).click();
    await listenerTab.click();
  }
  await expect(listener, `로드밸런서는 ACTIVE/ONLINE이지만 SSL 리스너 ${options.name}-l를 목록에서 확인하지 못했습니다.`)
    .toBeVisible();
  await expect(listener).toContainText('TERMINATED_HTTPS');
  await expect(listener).toContainText('443');
  await listener.getByRole('link').first().click();
  await expect(page.getByText(options.certificateName, { exact: true })).toBeVisible();
  return vip;
}
