# 🎯 Ceph SDS+ Automation Project Summary

## 📋 프로젝트 개요

**프로젝트명**: Ceph SDS+ 테스트 자동화 스크립트  
**작업일**: 2025년 1월 12일 (최신 업데이트)  
**목적**: Ceph 스토리지 서비스 (Cluster, Block, Object, File) 자동화 테스트 도구 개발  
**현재 버전**: v1.0.0

## 🗂️ 작업 내용

### ✅ 완료된 작업

#### **Ceph SDS+ 모듈 개발**
1. **Cluster 관리**
   - Pool 생성 (Replicated, Erasure Coded)
   - EC Profile 생성 및 관리
   - Erasure Pool 생성

2. **Block Storage (RBD)**
   - RBD Image 생성
   - RBD Image Snapshot 생성
   - Snapshot으로부터 Image 복원

3. **Object Storage (RGW)**
   - RGW User 생성
   - RGW User Role 생성
   - **RGW Bucket 생성** ✨
   - **RGW Bucket Lifecycle 설정** ✨
   - Bucket 삭제 (User 삭제 전 실행)

4. **File Storage (CephFS)**
   - CephFS 파일시스템 생성
   - CephFS 볼륨그룹 생성
   - CephFS 서브볼륨 생성
   - CephFS 스냅샷 생성

5. **Management**
   - NFS 서비스 생성/삭제
   - MDS 서비스 생성/삭제
   - RGW 서비스 생성/삭제

#### **최신 버그 수정 (2025년 1월 12일)**
- **RGW Bucket 생성 오류 해결**
  - 문제: `InvalidLocationConstraint` 오류 발생
  - 원인: 
    - `zonegroup` 값이 `"default"`로 하드코딩되어 실제 환경(`"main_zgzg"`)과 불일치
    - `bucketPolicy`가 복잡한 객체로 설정되어 API가 기대하는 `null` 형식과 불일치
    - `replication`이 `true`로 설정되어 추가 설정이 필요한 상태
  - 해결:
    - `zonegroup: "default"` → `"main_zgzg"`로 변경
    - `bucketPolicy: {복잡한 객체}` → `null`로 변경
    - `replication: true` → `false`로 변경
  - 수정 파일: `api-auto/ceph_sds_plus/ceph_object.sh` (405, 417, 419줄)

## 📁 디렉토리 구조

```
api-auto/
├── ceph_sds_plus/                    # Ceph SDS+ 모듈
│   ├── ceph_main.sh                  # Ceph 메인 메뉴
│   ├── ceph_cluster.sh               # Cluster/Pool 관리
│   ├── ceph_block.sh                 # RBD 블록 스토리지
│   ├── ceph_object.sh                # RGW 오브젝트 스토리지
│   ├── ceph_file.sh                  # CephFS 파일 스토리지
│   ├── ceph_management.sh            # 서비스/데몬 관리
│   ├── ceph_token_refresh.sh         # 토큰 관리
│   ├── ceph_common.sh                # 공통 함수
│   └── ids.env                       # 생성된 리소스 ID 저장
└── CEPH_PROJECT_SUMMARY.md           # 프로젝트 요약 문서
```

## 🚀 주요 기능

### Ceph SDS+ 메뉴
```bash
CEPH SDS+ TEST MENU >
 1) Create    - 리소스 생성
 2) Delete    - 리소스 삭제
 3) Show IDs  - 저장된 리소스 ID 보기
 4) Clear IDs - 저장된 리소스 ID 초기화
 b) Back to MAIN MENU
 0) Exit
```

### Create Resources 기능

#### 1. Cluster 관리
- Pool 생성 (Replicated)
- EC Profile 생성
- Erasure Pool 생성

#### 2. Block Storage (RBD)
- RBD Image 생성
- RBD Image Snapshot 생성

#### 3. Object Storage (RGW)
- RGW User 생성
- RGW User Role 생성
- RGW Bucket 생성
- RGW Bucket Lifecycle 설정

#### 4. File Storage (CephFS)
- CephFS 파일시스템 생성
- CephFS 볼륨그룹 생성
- CephFS 서브볼륨 생성
- CephFS 스냅샷 생성

#### 5. Management
- NFS 서비스 생성
- MDS 서비스 생성
- RGW 서비스 생성

## 🔧 기술 스택

- **언어**: Bash Script
- **의존성**: jq, curl
- **인증**: JWT 토큰 기반 (자동 갱신)
- **로그**: 상세 실행 로그 기록
- **모듈화**: 독립적인 스크립트 구조

## 📝 사용 방법

```bash
# 1. 디렉토리 이동
cd api-auto

# 2. 환경 설정
cp common/env.sh.template common/env.sh
vim common/env.sh  # 환경 변수 설정

# 3. 실행
./main.sh
# 메뉴에서 "3) Ceph SDS+ (스토리지 테스트)" 선택
```

## 🐛 주요 버그 수정 이력

### 2025년 1월 12일 - RGW Bucket 생성 오류 수정

**문제**: RGW Bucket 생성 시 `InvalidLocationConstraint` 오류 발생

**원인 분석**:
1. `zonegroup` 값이 `"default"`로 하드코딩되어 실제 환경의 `"main_zgzg"`와 불일치
2. `bucketPolicy`가 복잡한 AWS S3 정책 객체로 설정되어 API가 기대하는 `null` 형식과 불일치
3. `replication: true`로 설정되어 추가 설정이 필요한 상태

**수정 내용**:
```diff
- "zonegroup": "default",
+ "zonegroup": "main_zgzg",

- "bucketPolicy": {
-   "Version": "2012-10-17",
-   "Statement": [...]
- },
+ "bucketPolicy": null,

- "replication": true,
+ "replication": false,
```

**수정 파일**: `api-auto/ceph_sds_plus/ceph_object.sh`

## 🎯 프로젝트 목표 달성

✅ **Ceph SDS+ 전용 모듈**: 독립적인 스크립트 구조  
✅ **자동화 스크립트**: 완전 자동화된 테스트 도구  
✅ **모듈화**: Cluster, Block, Object, File, Management 별도 관리  
✅ **리소스 추적**: 생성된 리소스 ID 자동 저장 및 관리  
✅ **버그 수정**: RGW Bucket 생성 오류 해결

## 📊 파일 통계

- **총 파일 수**: 9개
- **스크립트 파일**: 8개
- **설정 파일**: 1개 (ids.env)
- **문서 파일**: 1개 (CEPH_PROJECT_SUMMARY.md)

### 스크립트 파일 상세
- **메인**: ceph_main.sh
- **공통**: ceph_common.sh, ceph_token_refresh.sh
- **기능별**: ceph_cluster.sh, ceph_block.sh, ceph_object.sh, ceph_file.sh, ceph_management.sh

## 🔄 다음 단계

1. **환경 설정**: `common/env.sh` 파일에서 실제 환경 변수 설정
2. **테스트 실행**: 실제 Ceph SDS+ 환경에서 테스트 수행
   - Cluster → Block → Object → File → Management 순서로 테스트 권장
3. **로그 확인**: 테스트 결과 검증
   - `logs/` 디렉토리에서 각 스크립트별 로그 확인
4. **추가 기능 개발**: 
   - RGW Bucket 정책 설정 기능
   - RGW Bucket 버전 관리 기능
   - CephFS 쿼터 관리 기능

## 🏗️ 구조 개선 사항

- **모듈화**: Ceph 관련 파일들을 `ceph_sds_plus/` 디렉토리로 분리
- **일관성**: 기존 api-auto 구조와 동일한 형태로 구성
- **확장성**: 향후 다른 Ceph 기능 추가 시 용이한 구조
- **유지보수성**: 각 모듈별 독립적인 관리 가능
- **기능별 분리**: Ceph 서비스별 스크립트 분리 (Cluster, Block, Object, File, Management)
- **의존성 관리**: 리소스 생성/삭제 순서 최적화
- **명명 규칙**: 일관된 리소스 명명 규칙 적용 (`bqa-{type}-{timestamp}`)

---

**작성자**: AI Assistant  
**작성일**: 2025년 1월 12일  
**최신 버전**: v1.0.0 (RGW Bucket 생성 버그 수정)

