import {
  getIdsEnv,
  IDS_KEYS,
  resourceNameTimestampSuffix,
  saveIdsEnv,
} from '../../support/env';

/*
 * INT-CON-014 DHCP 인스턴스에 의존하는 Nova TC 공통 확인.
 * 014 1단계(생성·ACTIVE 대기)가 실패하면(ERROR, 시간 초과 등) 이번 실행 RUN_STAMP를 기록하고,
 * 같은 실행의 DHCP 의존 TC는 시작하자마자 FAIL로 끝낸다(ERROR VM·이전 회차 VM으로 진행하며 시간을 쓰지 않게).
 * 다른 실행의 기록은 무시하므로 다음 실행·개별 실행은 영향이 없다.
 */

/** 014 1단계 실패 시 호출한다. */
export function markDhcpInstanceFailed(): void {
  saveIdsEnv(IDS_KEYS.DHCP_INSTANCE_FAILED_RUN, resourceNameTimestampSuffix());
}

/** DHCP 의존 TC 시작 시 호출한다. 이번 실행에서 014가 실패했으면 바로 FAIL. */
export function assertDhcpInstanceUsable(): void {
  if (getIdsEnv(IDS_KEYS.DHCP_INSTANCE_FAILED_RUN) === resourceNameTimestampSuffix()) {
    throw new Error(
      '이번 실행에서 INT-CON-014 DHCP 인스턴스 생성이 실패해(ERROR 등) 이 TC는 진행하지 않고 FAIL 처리합니다. '
      + 'INT-CON-014 실패 원인을 먼저 확인하세요.',
    );
  }
}
