import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  requireMetadataImageName,
  saveIdsEnv,
} from '../../support/env';
import { switchProject } from '../../utils';
import {
  createOctaviaBackendInstance,
  createThresholdLoadBalancer,
  waitInstanceActive,
  waitLoadBalancerReady,
} from './octavia-ui';

export async function verifyThresholdAutoscalingLoadBalancer(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  const volumeTypeName = requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  const imageName = requireMetadataImageName();

  await switchProject(page, projectName);

  const instanceName = generateResourceName('scale');
  await createOctaviaBackendInstance(page, {
    name: instanceName,
    imageName,
    flavorName,
    networkName,
    subnetName,
    securityGroupName,
    volumeTypeName,
  }, projectName);
  saveIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME, instanceName);
  await captureStep(page, testInfo, 'INT_CON_036-instance-created');

  await waitInstanceActive(page, instanceName, projectName);
  await captureStep(page, testInfo, 'INT_CON_036-instance-active');

  const lbName = generateResourceName('lbt');
  await createThresholdLoadBalancer(page, {
    name: lbName,
    networkName,
    subnetName,
    memberNames: [instanceName],
    referenceInstanceName: instanceName,
    imageName,
    flavorName,
    scaleInCpu: '30',
    scaleOutCpu: '50',
    scaleInDuration: '1',
    scaleOutDuration: '1',
    scaleInCount: '1',
    scaleOutCount: '3',
  }, projectName);
  saveIdsEnv(IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME, lbName);
  await waitLoadBalancerReady(page, lbName, projectName);
  await captureStep(page, testInfo, 'INT_CON_036-success');
}
