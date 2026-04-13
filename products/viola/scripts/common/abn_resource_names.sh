#!/bin/bash
# =============================================================================
# 시나리오 90 (비정상 dataset) 리소스 이름 — 접미사(suffix)로 실행 시점 구분
# create / delete 양쪽에서 동일 함수로 export 해야 이름이 일치합니다.
# suffix 예: date '+%y%m%d%H%M' → 10자리 (yymmddhhmm)
# =============================================================================

abn_export_resource_names() {
    local sfx="${1:?ABN 이름 접미사(suffix) 필요}"

    export ABN_DEPLOY_PROBE_HTTP="bqa-probe-invalid-path-${sfx}"
    export ABN_SVC_PROBE="bqa-probe-svc-${sfx}"
    export ABN_POD_PROBE="bqa-probe-pod-${sfx}"

    export ABN_DEPLOY_PROBE_TCP="bqa-probe-port-${sfx}"
    export ABN_SVC_PROBE_TCP="bqa-probe-svc-tcp-${sfx}"

    export ABN_SVC_PROBE_EXEC="bqa-probe-svc-exec-${sfx}"
    export ABN_DEPLOY_PROBE_EXEC="bqa-probe-exec-${sfx}"

    export ABN_SVC_PROBE_EXEC2="bqa-probe-svc-exec2-${sfx}"
    export ABN_DEPLOY_PROBE_EXEC2="bqa-probe-exec2-${sfx}"

    export ABN_SVC_PROBE_HOST="bqa-probe-svc-host-${sfx}"
    export ABN_DEPLOY_PROBE_HOST="bqa-probe-host-header-${sfx}"

    export ABN_PVC_INVALID_SC="bqa-pvc-test-${sfx}"
    export ABN_POD_PVC_MOUNT="bqa-pvc-mount-pod-${sfx}"

    export ABN_POD_MISMATCH="bqa-mismatch-pod-${sfx}"
    export ABN_SVC_MISMATCH="bqa-mismatch-service-${sfx}"

    export ABN_SVC_SIDECAR="bqa-sidecar-svc-${sfx}"
    export ABN_POD_SIDECAR="bqa-sidecar-pod-${sfx}"

    export ABN_POD_OVERLOAD="bqa-resource-overload-pod-${sfx}"
    export ABN_POD_READONLY="bqa-readonly-violation-pod-${sfx}"

    export ABN_POD_MISSING_CM="missing-config-pod-${sfx}"
    export ABN_CONFIGMAP_FIX="non-existent-config-${sfx}"
    export ABN_POD_MISSING_SECRET="missing-secret-pod-${sfx}"
    export ABN_SECRET_FIX="non-existent-secret-${sfx}"

    export ABN_PV_BOUND="bound-test-pv-${sfx}"
    export ABN_PVC_FIRST="bqa-first-pvc-${sfx}"
    export ABN_PVC_SECOND="bqa-second-pvc-${sfx}"

    export ABN_PV_RWO="rwo-pv-${sfx}"
    export ABN_PVC_RWX="rwx-pvc-${sfx}"

    export ABN_PV_SMALL="bqa-small-pv-${sfx}"
    export ABN_PVC_LARGE="large-pvc-${sfx}"

    export ABN_HPA_STARVING="starving-hpa-${sfx}"
    export ABN_DEPLOY_NO_LIMIT="no-limit-deploy-${sfx}"
}
