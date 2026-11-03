import { expect, type Page, type TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, resource, step } from '../../../../common/log/contrabass-run-log';
import { generateResourceName, IDS_KEYS, requireIdsEnv, selectedImageName, TEST_ENV } from '../../support/env';
import { createNovaInstance, waitForInstancesReady } from '../../support/nova-instance';
import { openPreparedGuestConsole, readGuestConsoleText, runGuestConsoleCommands } from '../../support/console';
import { switchContrabassProject } from '../../support/project';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import { createSslLoadBalancer, readSslCertificateFile, registerSslCertificate, verifySslLoadBalancer, type SslLoadBalancerOptions } from '../../support/barbican';

async function expectConsoleMarker(page: Page, suffix: string): Promise<void> {
  await expect.poll(() => readGuestConsoleText(page), {
    timeout: 60_000,
    intervals: [2_000],
    message: `게스트 명령 성공 결과 ${suffix}를 확인하지 못했습니다.`,
  }).toMatch(new RegExp(`^\\s*${suffix.replaceAll('_', '[_ ]')}\\s*$`, 'm'));
}

async function openBackendConsole(page: Page, name: string): Promise<Page> {
  const consolePage = await openPreparedGuestConsole(
    page, page.context(), name, undefined, TEST_ENV.guestUsername!, TEST_ENV.guestPassword!,
  );
  try {
    await consolePage.keyboard.press('Control+u');
    return consolePage;
  } catch (error) {
    await consolePage.close().catch(() => undefined);
    throw error;
  }
}

async function prepareBackend(page: Page, instanceName: string, testInfo: TestInfo, index: number): Promise<void> {
  const consolePage = await openBackendConsole(page, instanceName);
  try {
    await runGuestConsoleCommands(consolePage, [
      'systemctl start nginx',
      "systemctl is-active --quiet nginx && curl -fsS --max-time 10 http://127.0.0.1/ >/dev/null && printf 'BACKEND_%s\\n' OK",
    ], undefined, { fastTyping: true, typingDelayMs: 40 });
    await expectConsoleMarker(consolePage, 'BACKEND_OK');
    await captureStep(consolePage, testInfo, `INT-CON-051-backend-${index}`);
  } finally {
    await consolePage.close().catch(() => undefined);
    await page.bringToFront();
  }
}

/** 모든 VM의 생성 완료를 먼저 확인한 뒤 백엔드 서비스를 준비한다. */
export async function prepareSslBackends(page: Page, names: readonly string[], testInfo: TestInfo): Promise<void> {
  const prefix = TEST_ENV.resourcePrefix.endsWith('-') ? TEST_ENV.resourcePrefix : `${TEST_ENV.resourcePrefix}-`;
  await waitForInstancesReady(page, names, { searchText: `${prefix}ssl-vm` });
  for (const [index, name] of names.entries()) {
    detail({ instance: name, action: '웹콘솔 nginx 준비 시작' });
    await prepareBackend(page, name, testInfo, index + 1);
  }
}

export async function verifySslOffloading(page: Page, testInfo: TestInfo): Promise<void> {
  if (!TEST_ENV.sslCertPath) throw new Error('TEST_SSL_CERT_PATH에 PKCS#12 인증서 파일을 설정하세요.');
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-051에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }
  const certificate = readSslCertificateFile(TEST_ENV.sslCertPath);
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  const certificateName = generateResourceName('ssl-cert');
  const instance1 = generateResourceName('ssl-vm1');
  const instance2 = generateResourceName('ssl-vm2');
  const lb: SslLoadBalancerOptions = {
    name: generateResourceName('ssl-lb'),
    certificateName,
    networkName,
    subnetName,
    memberNames: [instance1, instance2],
  };

  await step(1, 7, '사전조건 자원 확인', async () => {
    await switchContrabassProject(page, TEST_ENV.projectName);
    detail({ project: TEST_ENV.projectName, network: networkName, subnet: subnetName });
    for (const [menu, name] of [
      [CONTRABASS_MENU.flavor, flavorName],
      [CONTRABASS_MENU.image, selectedImageName()],
      [CONTRABASS_MENU.securityGroup, securityGroupName],
    ] as const) {
      await openContrabassMenuList(page, menu);
      try {
        await findTableRow(page, name);
      } catch (cause) {
        throw new Error(`INT-CON-051 사전조건 ${menu.item} "${name}"을 찾지 못했습니다. 현재 환경의 ids.env와 사전조건 자원을 확인하세요.`, { cause });
      }
    }
  });
  await step(2, 7, 'SSL 인증서 UI 등록', async () => {
    await registerSslCertificate(page, certificateName, certificate);
    detail({ name: certificateName });
    await captureStep(page, testInfo, 'INT-CON-051-certificate');
  });
  await step(3, 7, 'SSL 전용 인스턴스 두 대 생성', async () => {
    for (const [name, idsKey] of [
      [instance1, IDS_KEYS.BARBICAN_INSTANCE1_NAME],
      [instance2, IDS_KEYS.BARBICAN_INSTANCE2_NAME],
    ] as const) {
      await createNovaInstance(page, {
        // DHCP는 저장된 세그먼트에서 자동 IP 할당한다. subnetName은 수동 IP 입력 옵션이다.
        role: 'DHCP', name, idsKey, flavorName, networkName,
        description: 'BQA Test SSL Backend Instance',
        skipStatusWait: true,
      });
      resource('CREATED', 'instance', name);
      detail({ name, network: networkName });
    }
  });
  await step(4, 7, '전용 인스턴스 및 nginx 응답 확인', async () => {
    await prepareSslBackends(page, [instance1, instance2], testInfo);
  });
  await step(5, 7, 'HTTPS 로드밸런서 UI 생성', async () => {
    await createSslLoadBalancer(page, lb);
    resource('CREATED', 'load_balancer', lb.name);
    detail({ name: lb.name, certificate: certificateName, members: [instance1, instance2].join(', ') });
  });
  let vip = '';
  await step(6, 7, '로드밸런서 상태 및 SSL 인증서 연결 확인', async () => {
    vip = await verifySslLoadBalancer(page, lb);
    detail({ vip });
    await captureStep(page, testInfo, 'INT-CON-051-listener');
  });
  await step(7, 7, '웹 콘솔 인증서 및 HTTPS 통신 검증', async () => {
    await verifySslGuestTraffic(page, instance1, vip, certificate.fingerprint, testInfo);
  });
}


/** 등록한 인증서의 지문과 HTTPS 응답을 두 명령으로 확인한다. */
export async function verifySslGuestTraffic(
  page: Page, instanceName: string, vip: string, fingerprint: string, testInfo: TestInfo,
): Promise<void> {
    const consolePage = await openBackendConsole(page, instanceName);
    try {
      const expectedFingerprint = fingerprint.match(/.{2}/g)!.join(':');
      await runGuestConsoleCommands(consolePage, [
        `timeout 20 openssl s_client -connect ${vip}:443 -servername lb-test.local </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 | grep -Fxi 'sha256 Fingerprint=${expectedFingerprint}' && printf '\\nCERT_OK\\n'`,
      ], undefined, { fastTyping: true, typingDelayMs: 40 });
      // grep -Fx는 서버가 출력한 지문 전체가 기대값과 같을 때만 성공한다.
      // OCR로 64자리 숫자를 보정하지 않고, 실제 비교가 성공한 결과만 읽는다.
      await expectConsoleMarker(consolePage, 'CERT_OK');
      await captureStep(consolePage, testInfo, 'INT-CON-051-server-certificate');
      await runGuestConsoleCommands(consolePage, [
        `curl -ki --max-time 20 https://${vip}/`,
      ], undefined, { fastTyping: true, typingDelayMs: 40 });
      await expect.poll(async () => {
        const text = await readGuestConsoleText(consolePage);
        return /HTTP\/(?:1\.[01]|2|3)\s+200\b/i.test(text)
          && /<!DOCTYPE\s+html>|<html>|Welcome to nginx/i.test(text);
      }, {
        timeout: 60_000,
        intervals: [2_000],
        message: 'HTTPS 응답에 HTTP 200과 nginx HTML 본문이 표시되어야 합니다.',
      }).toBe(true);
      detail({ certificate: 'SHA-256 지문 일치', https: 'HTTP 200', vip });
      await captureStep(consolePage, testInfo, 'INT-CON-051-success');
    } finally {
      await consolePage.close().catch(() => undefined);
      await page.bringToFront();
    }
}
