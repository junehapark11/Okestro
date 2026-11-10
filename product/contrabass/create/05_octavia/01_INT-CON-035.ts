import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  requireMetadataImageName,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { findTableRow } from '../../ui/table';
import {
  createOctaviaBackendInstance,
  createRoundRobinLoadBalancer,
} from './octavia-ui';

export async function verifyRoundRobinLoadBalancer(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = TEST_ENV.projectName;
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  const volumeTypeName = requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  const imageName = requireMetadataImageName();


  const instance1 = generateResourceName('lb1');
  const instance2 = generateResourceName('lb2');
  await step(1, 4, '백엔드 인스턴스 lb1 생성 요청', async () => {
    detail({ name: instance1, project: projectName, image: imageName, flavor: flavorName, network: networkName });
    await createOctaviaBackendInstance(page, {
      name: instance1,
      imageName,
      flavorName,
      networkName,
      subnetName,
      securityGroupName,
      volumeTypeName,
    }, projectName);
    saveIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE1_NAME, instance1);
    resource('CREATED', 'instance', instance1);
    await captureStep(page, testInfo, 'INT-CON-035-instance1-created');
  });

  await step(2, 4, '백엔드 인스턴스 lb2 생성 요청', async () => {
    detail({ name: instance2 });
    await createOctaviaBackendInstance(page, {
      name: instance2,
      imageName,
      flavorName,
      networkName,
      subnetName,
      securityGroupName,
      volumeTypeName,
    }, projectName);
    saveIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE2_NAME, instance2);
    resource('CREATED', 'instance', instance2);
    await captureStep(page, testInfo, 'INT-CON-035-instance2-created');
  });

  await step(3, 4, '백엔드 인스턴스 ACTIVE / RUNNING 확인', async () => {
    const instances = [instance1, instance2];
    await waitForInstancesReadyByApi(page, instances, projectName);
    for (const [index, name] of instances.entries()) {
      await findTableRow(page, name);
      await captureStep(page, testInfo, `INT-CON-035-instance${index + 1}-active`);
    }
    detail({ active: `${instance1}, ${instance2}` });
  });

  const lbName = generateResourceName('lbd');
  await step(4, 4, '라운드 로빈 로드밸런서 생성', async () => {
    detail({ name: lbName, members: `${instance1}, ${instance2}`, subnet: subnetName });
    await createRoundRobinLoadBalancer(page, {
      name: lbName,
      networkName,
      subnetName,
      memberNames: [instance1, instance2],
      referenceInstanceName: instance1,
    }, projectName);
    saveIdsEnv(IDS_KEYS.OCTAVIA_LB_NAME, lbName);
    resource('CREATED', 'load_balancer', lbName);
    // 프로비저닝 ACTIVE는 여기서 기다리지 않고, 로드밸런서를 실제로 쓰는 lb1 웹콘솔 진입 전에 확인한다.
    await captureStep(page, testInfo, 'INT-CON-035-success');
  });
}
