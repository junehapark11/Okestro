#!/bin/bash
# shellcheck disable=SC1091
source "$(dirname "$0")/viola_batch_menu.sh"

viola_batch_req_init_state
viola_batch_parse_and_toggle_req_selection "2,3" || exit 1
echo "2,3 helm=${_vl_batch_req_on[helm]} sc=${_vl_batch_req_on[storageclass]}"

viola_batch_req_init_state
viola_batch_parse_and_toggle_req_selection "2-3" || exit 1
echo "2-3 helm=${_vl_batch_req_on[helm]} sc=${_vl_batch_req_on[storageclass]}"

viola_batch_req_init_state
viola_batch_parse_and_toggle_req_selection "1,2,3" || exit 1
viola_batch_apply_scope_from_requirements
echo "ORDER=${VL_BATCH_CREATE_ORDER[*]}"
echo "LABEL=${VIOLA_BATCH_SCOPE_LABEL}"
