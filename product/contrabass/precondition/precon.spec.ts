import {
  test,
  expect,
} from '../../../common/fixtures';

import {
  UI_TIMEOUT,
  captureStep,
  clickMenuItem,
  clickTableName,
  openMenuGroup,
  runStep,
} from '../../../common/utils/actions';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Contrabass Precondition',
  async ({ page }, testInfo) => {
    test.setTimeout(420_000); // 시나리오 수행 시 소요되는 시간 설정(해당 부분 없으면 playwright 기본 30초로 설정됨)

    await runStep(
      'INT-CON-004 | 이미지 생성 (사전조건)',
      async () => {
        await openMenuGroup(
          page,
          '기본 설정',
        );

        await clickMenuItem(
          page,
          '이미지',
        );

        await captureStep(
          page,
          testInfo,
          '01-image',
        );
      },
    );

    await runStep(
      'INT-CON-011 | 키페어 생성 확인',
      async () => {
        await clickMenuItem(
          page,
          '키페어',
        );
        await captureStep(
          page,
          testInfo,
          '02-key-pair',
        );
      },
    );

    await runStep(
      'INT-CON-005 | 인스터스 유형 설정 (사전조건)',
      async () => {
        await clickMenuItem(
          page,
          '인스턴스 유형',
        );
        await captureStep(
          page,
          testInfo,
          '03-instance-type',
        );
      },
    );

    await runStep(
      'INT-CON-037 | 볼륨 그룹 타입 선택 (사전조건)',
      async () => {
        await clickMenuItem(
          page,
          '볼륨 그룹 타입',
        );
        await captureStep(
          page,
          testInfo,
          '04-volume-group-type',
        );
      },
    );

    await runStep(
      'INT-CON-006 | 내부 네트워크 생성 (사전조건)',
      async () => {
        await openMenuGroup(
          page,
          'VPC',
        );
        await clickMenuItem(
          page,
          '세그먼트',
        );
        await captureStep(
          page,
          testInfo,
          '05-segment',
        );

        await clickTableName(
          page,
          '*-net-st-*',
        );
        await captureStep(
          page,
          testInfo,
          '06-subnet',
        );
      },
    );
  },
);
