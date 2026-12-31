# AURA for macOS

macOS를 위한 네이티브 64-bit DSP 하이레졸루션 오디오 플레이어입니다.

- **배포 웹사이트 (GitHub Pages)**: https://mobil0010.github.io/AURA-mac/
- **최신 DMG 다운로드**: https://github.com/Mobil0010/AURA-mac/releases/latest
- **Android 버전**: https://github.com/Mobil0010/AURA

## 주요 기능

- **64-bit 부동소수점 DSP & libsoxr VHQ 리샘플러**: 20밴드 파라메트릭 EQ, 7밴드 그래픽 EQ, AutoEQ 온라인 검색, EqualizerAPO 가져오기/내보내기, 자동 프리앰프 헤드룸 보정(EQ 꺼짐 시 자동 우회), 다이내믹 베이스, 크로스피드, 소프트 리미터, TPDF/노이즈 셰이핑 디더링
- **비트퍼펙트 · 네이티브 DSD**: FLAC, ALAC, WAV, AIFF, MP3, M4A, AAC, OPUS, OGG, DSD(`.dsf`/`.dff`), 갭리스 재생, CoreAudio 독점(Hog) 모드, DAC 샘플레이트 자동 일치, 실시간 오디오 신호 경로 확인
- **Apple Music · Spotify 외부 앱 오디오 DSP & 통합 제어**: macOS 14.2+ 공식 CoreAudio Process Tap(별도 가상 드라이버 불필요), 출력 샘플레이트(44.1 / 48 / 96 kHz 등) 직접 선택, 메타데이터 · 앨범아트 · 재생/탐색/셔플/반복 제어
- **60fps 실시간 가사**: 폴더 내 `.lrc` 자동 인식(UTF-8/UTF-16/EUC-KR/Shift-JIS 다중 인코딩 지원), LRCLIB 온라인 검색, 싱크 오프셋 조절
- **Apple Liquid Glass 네이티브 macOS UI**: 다크/라이트 모드 완벽 대응, AURA 민트-그린 테마, 전역 글자 크기 5단계, 하위 폴더 · 앨범 · 아티스트 격자/목록 보기, 마우스 뒤로/앞으로 계층 탐색, 창 크기/위치 기억
- **네트워크 · 편의 도구**: 같은 Wi-Fi 브라우저 리모컨(QR), UPnP/DLNA 캐스트, BS.1770 ReplayGain 분석, 취침 타이머(5초 페이드 아웃), A–B 구간 반복, 북마크, 청취 통계, JSON 백업/복원, GitHub 자동 업데이트

## 시스템 요구 사항

- **macOS 14.0 Sonoma 이상** (Apple Silicon `arm64` & Intel `x86_64` 유니버설 바이너리)
- 외부 앱 오디오 캡처(CoreAudio Process Tap): **macOS 14.2 이상**
- Apple Liquid Glass 네이티브 효과: **macOS 26 이상** (macOS 14–25에서는 머티리얼 UI로 자동 호환)

## 소스에서 빌드하기

Xcode Command Line Tools만 있으면 별도 외부 패키지 없이 바로 빌드할 수 있습니다.

```bash
bash build-dmg.sh
```

빌드 산출물은 `dist/AURA-macOS-<버전>.dmg`에 생성되며, 실행 전 핵심 DSP·디코더·가사·네트워크·탐색 단위 테스트가 자동으로 실행됩니다.

## 라이선스 및 오픈소스 고지

- 본 프로젝트에는 네이티브 고품질 리샘플링을 위해 `libsoxr` (LGPL-2.1-or-later) 소스가 `Native/` 경로에 포함되어 있습니다.
