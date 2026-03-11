# env_setup.sh — 공통 환경변수 설정 인터페이스

## 현재 역할

- **진입점**: `main.sh`에서 제품 선택 후 `show_current_env "$PRODUCT"`, `input_env_values "$PRODUCT"` 호출
- **제품 식별**: 인자 `product` (예: CONTRABASS, Ceph, BF) 하나로 동작 분기
- **공통**: env.sh 경로, ENV_VARS 저장/로드, 파일 읽기/쓰기, 확인 화면은 제품 무관

---

## 이미 공통으로 잘 쓰이는 부분

| 기능 | 설명 |
|------|------|
| `get_env_file_path` | PROJECT_ROOT/ENV_SETUP_SCRIPT_DIR 기준으로 env.sh 경로 반환 (제품 무관) |
| `show_current_env "$product"` | `get_required_vars_for_product`로 변수 목록을 가져와 출력 (제품만 넘기면 됨) |
| `load_current_values_to_vars`, `update_common_env`, `confirm_env_values` | 변수 목록만 제품별로 다르고, 로직은 공통 |
| `init_env_vars`, `set_env_var`, `get_env_var`, `write_single_var_to_env_file` | 제품과 무관한 공통 유틸 |

→ **새 제품을 추가할 때 “변수 목록”과 “입력/가이드 규칙”만 정의하면 나머지는 재사용 가능.**

---

## 제품별로 갈라져 있는 부분 (확장 시 손댈 곳)

### 1. 변수 목록: `get_required_vars_for_product()`

- **현재**: `if [[ "$product" == "CONTRABASS" ]]; then ... elif BF ... elif Ceph ...`
- **개선 방향**:  
  - 새 제품 추가 시 이 함수에 `elif [[ "$product" == "새제품" ]]; then vars+=(...)` 한 블록만 추가하면 됨.  
  - 나중에 제품이 많아지면 `config/env/products.conf` 같은 설정 파일로 변수 목록을 빼고, 이 함수는 “설정 읽기”만 하도록 바꿀 수 있음.

### 2. 인증 모드 (CONTRABASS 전용)

- **현재**: `input_env_values` 안에서 `if [[ "$product" == "CONTRABASS" ]]; then` 으로 인증 방식(COOKIE_HEADER / ACCESS_TOKEN) 선택 후, 변수 필터링.
- **공통화 방향**:  
  - “이 제품은 인증 모드 선택이 있다”를 설정으로 두고 (예: 제품별 설정에서 `AUTH_MODES="COOKIE_HEADER ACCESS_TOKEN"`),  
  - `input_env_values`는 `product`만 보고 “인증 모드 있음/없음 + 선택지”를 판단하도록 하면, 다른 제품도 같은 방식으로 확장 가능.

### 3. 변수별 가이드 문구: `input_env_values` 내부 `case "$var" in`

- **현재**: DOMAIN, COOKIE_HEADER, PROVIDER_ID, IMAGE_ID 등 하드코딩된 `case` + echo.
- **개선 방향**  
  - **단기**: `print_var_guide(product, var)` 같은 함수로 빼서, `case "$var" in`은 이 함수 호출만 하게 하기. 새 제품/변수 추가 시 이 함수 한 곳만 수정.  
  - **중기**: 제품·변수별 가이드를 파일로 분리 (예: `config/env/guides_contrabass.sh`, `guides_bf.sh`)하고, `product`에 따라 source 후 해당 제품 가이드만 사용.

### 4. DOMAIN 파생 처리 (BF_DOMAIN, CEPH_DOMAIN)

- **현재**: CONTRABASS + DOMAIN 입력 시에만 `apply_domain_derived_to_env_file` 호출.
- **공통화**: “DOMAIN을 기준으로 다른 URL 변수를 채우는 규칙”을 제품별 설정(또는 작은 함수)으로 두고, `product`에 따라 적용 여부와 대상 변수만 바꾸면 다른 제품도 같은 패턴으로 확장 가능.

---

## 진행 방향 제안

### 1단계: 계약 정리 + 확장 포인트 문서화 (지금 바로)

- **공통 인터페이스**로 쓰이려면 “제품 추가 시 수정할 곳”이 명확해야 함.
- **권장**: `env_setup.sh` 상단 주석에 아래를 추가.
  - `show_current_env(product)`, `input_env_values(product)` 가 공통 진입점.
  - 새 제품 추가 시:
    1. `get_required_vars_for_product()` 에 `elif [[ "$product" == "새제품" ]]; then vars+=(...)` 추가.
    2. (선택) 해당 제품용 인증 모드가 있으면 `input_env_values` 내 분기에 “새제품” 조건 추가.
    3. (선택) `print_var_guide`(또는 현재 case)에 새 제품/변수 가이드 추가.

### 2단계: 가이드 분리 (유지보수 편의)

- `case "$var" in` 블록을 **`print_var_guide(product, var)`** 하나로 모음.
- 같은 스크립트 안에 두고, 제품/변수별로 `echo "   ℹ️ ..."` 하는 부분만 이 함수로 이동.
- 효과: 새 변수/제품 추가 시 한 함수만 보면 됨.

### 3단계: 설정 기반 확장 (제품 수가 많아질 때)

- 제품별로 “필수 변수 목록”, “인증 모드 목록”, “DOMAIN 파생 규칙”을 설정 파일 또는 배열로 두고,
- `get_required_vars_for_product` / 인증 모드 선택 / DOMAIN 파생 적용이 모두 그 설정만 읽도록 변경.
- 그러면 `env_setup.sh`는 “제품 이름 + 설정”만 받는 진짜 공통 레이어가 됨.

---

## Ceph 관련 참고

- `get_required_vars_for_product("Ceph")` 는 현재 빈 목록 (`:`) 반환.
- Ceph는 main.sh에서 공급자 선택 등으로만 env를 채우고, `input_env_values`는 타지 않음.
- 따라서 “env 설정 메뉴에서 변수 입력”이 필요 없는 제품은, **변수 목록만 비워 두면** 기존 공통 흐름을 그대로 쓰면서 해당 제품만 입력 단계를 건너뛸 수 있음.

---

## 요약

- **지금도** `product` 하나로 제품별 변수 목록·인증 모드·가이드가 갈라져 있어서, 다른 제품을 “같은 인터페이스”로 붙이기는 가능함.
- **개선하면 좋은 부분**: (1) 확장 포인트를 주석/문서로 명확히, (2) 가이드 문구를 한 함수(또는 파일)로 모아 새 제품 추가를 쉽게, (3) 제품이 더 늘어나면 변수/인증/DOMAIN 파생을 설정으로 빼서 완전히 설정 기반으로 전환.

위 순서대로 적용하면, env_setup.sh를 “여러 제품에서 공통으로 쓰는 환경변수 설정 인터페이스”로 점진적으로 정리할 수 있습니다.
