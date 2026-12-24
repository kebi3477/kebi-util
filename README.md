# 케비 유틸리티 (kebi-util)

맥 상단(노치·메뉴 막대)에 사는 개인용 유틸리티 모음이에요. [Glance](https://github.com/jonnyoo/glance)(MIT)를 포크해서 만들었어요.

## 기능

- **얼굴 잠금 해제**: 맥 카메라로 얼굴을 인식해 잠금 화면을 풀어요. 노치 아래에 Face ID 스타일 애니메이션과 인식 소리가 나와요.
- **노치 데스크탑 전환**: 노치에 마우스를 올리면 데스크탑(Spaces)이 이름·미리보기·열린 앱 아이콘과 함께 펼쳐지고, 누르면 그 데스크탑으로 이동해요. 연필 버튼으로 데스크탑 이름을 지을 수 있고, 카드 오른쪽 위 × 버튼으로 그 데스크탑의 창을 모두 닫고 데스크탑을 지울 수 있어요. 카드를 꾹 눌러 끌면 데스크탑 순서가 바뀌고, 맨 끝 + 카드로 데스크탑을 추가해요(둘 다 Mission Control 을 잠깐 열어 처리해요). 미리보기는 그 데스크탑에 마지막으로 있었을 때의 화면이에요(화면 기록 권한 필요). 데스크탑이 바뀔 때마다(트랙패드 스와이프 포함) 노치에 번호와 이름이 잠깐 떠요.
- **그림판**: ⌃⌥D 나 노치 데스크탑 목록 끝의 "도구 모음" 카드로 흰 캔버스 창을 열어 펜으로 그려 설명해요. 색·굵기·지우개·되돌리기가 있고, ⇧ 를 누르고 그리거나 ⇧클릭하면 직선이고, 선택 도구(V)로 선을 골라 지우거나 옮겨요. − + 는 1px씩, [ ] 는 단계별로 굵기를 바꿔요. ⌘V 로 이미지를 붙여 넣어 옮기거나 모서리로 크기를 바꾸고, ⌘C 로 그림 전체를 이미지로 복사해요(⌘S 는 PNG 저장).
- **사무실 문 열기**: 도구 모음 카드의 1402호 칸을 누르면 출입 시스템(BioStar 2) API 로 문이 5초 열려요. 계정은 `~/Library/Application Support/dev.kebi.util/biostar.env`(BIOSTAR_URL·BIOSTAR_URL_FALLBACK·BIOSTAR_USER·BIOSTAR_PASSWORD)에서 읽고, 누가 언제 어느 문을 열었는지 `~/Library/Logs/KebiUtil/door-open.log` 에 남겨요. 사무실 내부망이나 Tailscale 로 서버에 닿아야 해요.
- **닫아도 안 잠김**: 도구 모음 카드의 칸을 누르면 `pmset -a disablesleep 1/0` 을 오가요. `sudo -n` 으로 먼저 시도하고, 안 되면 관리자 암호 창을 띄워요.
- **메뉴 막대 접기**: 화살표 왼쪽에 둔 앱 아이콘을 접었다 펴요(macOS 27 방식).
- **한국어 UI**

## 원본(Glance)과 다른 점

- Sparkle 자동 업데이트를 제거했어요. 직접 빌드한 코드만 실행돼요.
- 잠금 화면 애니메이션을 영상 대신 Face ID 스타일 벡터 그래픽으로 바꿨어요.
- 스캔 소리(유사도에 따라 높아짐), 성공·실패음, 얼굴 등록 효과음을 추가했어요.
- 메뉴 막대 접기를 추가했어요. [Hidden Bar](https://github.com/dwarvesf/hidden)(MIT)의 방식을 참고했어요.

## 보안 주의

웹캠은 깊이 센서가 없어서 Apple Face ID만큼 안전하지 않아요. 사진은 대체로 막지만 동영상은 확실히 막지 못해요. macOS에는 서드파티 앱이 로그인을 승인하는 API가 없어서, 얼굴이 맞으면 저장해 둔 암호를 잠금 화면에 대신 입력하는 방식으로 동작해요. 편의 기능이지 보안 강화 기능이 아니에요.

## 빌드

- macOS 15 이상, Xcode 26 이상
- `KebiUtil.xcodeproj`를 열고 서명 Team을 본인 계정으로 바꾼 뒤 실행하세요.

## 라이선스와 출처

- MIT © Jonathan Zhou (Glance 원저작자). [LICENSE](LICENSE)
- 서드파티 고지는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), 효과음 출처는 [KebiUtil/Resources/Sounds/CREDITS.md](KebiUtil/Resources/Sounds/CREDITS.md)를 보세요.

---

<details>
<summary>원본 Glance README</summary>

<h1 align="center">
  <br>
  <a href="https://tryglance.app"><img src="glance/Assets.xcassets/appicon.imageset/appicon.png" alt="Glance" width="150"></a>
  <br>
  Glance
  <br>
</h1>

<h3 align="center">Face unlock for your Mac</h3>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black.svg" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-black.svg" alt="Swift">
</p>

Glance brings the FaceID-like experience of your iPhone to a Mac near you. Unlock your Mac with a glance — no typing, no reaching for the TouchID key. Everything runs on-device using Apple's Vision
and Core ML frameworks, so your face data and your Mac password never touch the internet. The UI is built into your Macbook's notch with fluid dynamic island like animations.


https://github.com/user-attachments/assets/77438826-80a9-4ab2-9fc3-42407a2d0adb


---

> [!WARNING]
> ## Read before downloading
> ## Glance is not as secure as Apple's FaceID or TouchID
> 
> MacBooks don't come equipped with the depth sensors that make iPhone FaceID trustworthy and secure. An
> iPhone builds a 3D map of your face; a MacBook webcam sees a flat 2D image. That means:
> 
> - Glance defeats, with reasonable confidence, a printed photo and a photo on a phone screen (heavy liveness detection must be turned on)
> - Glance does not reliably defeat a video of you
> - macOS has no API that lets a third-party app authorize a login, so Glance unlocks by typing
>   your stored password on the lock screen
> 
> Glance is a convenience feature, not a security upgrade. Only continue if you accept the tradeoff.

## Installation

**Requirements:**
- macOS 15 Sequoia or later
- Apple Silicon or Intel Mac

<a href="https://github.com/jonnyoo/glance/releases/latest/download/Glance.dmg" target="_self"><img width="200" src="https://github.com/user-attachments/assets/cdb8af97-1ee2-4669-b7cb-dcfb56c9dd61" alt="Download for Mac" /></a>

Open the `.dmg` file and drag Glance to `/Applications`, then open it.


## Permissions

| Permission | Why |
|---|---|
| **Camera** | To see your face. Frames are processed in memory and never written to disk. |
| **Accessibility** | To type your password into the lock screen. |
| **Touch ID** | Gates the key that encrypts your face data and password. |

## How it works

1. Launch the app and follow the onboarding to enroll your face. Glance guides you through capturing your face, turning your head in nine
   directions. Each frame becomes a 512-number *embedding* — a mathematical fingerprint — and the
   image is thrown away.
2. Enter your Mac password once, encrypted behind Touch ID.
3. When your Mac locks or wakes from sleep, the animation appears in the notch and starts searching for a face.
4. If it's you — and the liveness checks agree you're a real person — Glance types the
   password and you're in.

## Features

| Feature | Description |
|---|---|
| **Face unlock** | Triggers on wake, on lock, or on pressing space at the lock screen. Pick any combination. |
| **Multiple identities** | Enroll several people, or several versions of yourself — with glasses, a beard, different lighting. Toggle any of them off without deleting. |
| **Liveness checks** | Watches for the motion and reflections that separate a real face from a photo. *Light* or *Heavy* strictness, or off. |
| **Notch UI** | A closed pill that expands into a scan animation with success and failure states. Hover to retry — or turn animations off entirely and Glance stays invisible. |
| **Camera & display** | Choose which camera to use, including different cameras for the built-in display vs. an external monitor. |
| **Auto-locking sessions** | The Touch ID session re-locks itself after an idle period you choose, so an unattended Mac doesn't stay authorized forever. |
| **Trackpad haptics** | Hovering over the notch will trigger haptics |
| **Notchless Mac support** | Macs without a notch will be replaced with a pill-shape, dynamic island style design. |
| **Your data, your call** | Edit or delete your enrolment or stored password at any time. The encrypted files are removed immediately. |

---

# Privacy and Security

Glance is designed to keep biometric data and credentials on-device.

### Face data

Glance never stores camera images. During enrollment, each captured face is converted into a **512-dimensional embedding** using an ArcFace-based Core ML model. The original frame is then discarded.

Embeddings are stored locally and encrypted with **AES-GCM**.

### Credentials

Your Mac password is stored as encrypted data and is never written to disk in plaintext. The encryption key is a **256-bit AES key stored in the macOS Keychain**, protected by `userPresence` — requiring Touch ID or your device password.

The key is only held in memory while an authorized Glance session is active.

### Unlock pipeline

Glance won't type your password simply because a face matches. An unlock requires all of the following:

1. A valid Glance session is authorized.
2. The Mac is actually at the lock screen.
3. An enabled identity matches above the configured similarity threshold.
4. Liveness checks accept the detected face.
5. Accessibility permission is available to enter the password.

Face recognition and liveness detection run independently and must both succeed before the password is entered. 

### Local by design

Face recognition, face enrollment, and liveness detection run entirely on-device using Vision and Core ML. Glance does not send face data, camera frames, or credentials to a server.


### How it tells a face from a photo

Five independent cues over a rolling ~2s window, in two roles:

- **Deny cues** are evidence of a spoof — screen glare, or a device-shaped rectangle framing the
face. Either one fails the scan outright and overrides anything else.
- **Confirm cues** are evidence of a real face — flat-vs-3D landmark geometry, nose parallax
across head turns, blinks. Any one is enough, and their absence is never a failure, since a
live person can sit still and not blink.

Light detection only include deny cues. Heavy detection includes both deny and confirm cues.

### Face Lab

Face Lab is a hidden debug console to test face recognition and liveness detection with real values.

**To open it:** Settings → About, then click the app icon 5 times. A
debug section should appear in the sidebar.

---


## Building from source

### Prerequisites

- macOS 15+
- Xcode 26+



### Installation

1. Clone repository:
  ```bash
   git clone https://github.com/jonnyoo/glance.git
   cd glance
  ```
2. Open in Xcode:
  ```bash
   open glance.xcodeproj
  ```
3. Run the project:
  - Click `run` or press `Cmd + R`.



## Contributing

Not currently accepting PRs. Feel free to fork this project.

App feedback goes to [tryglance.app/feedback](https://tryglance.app/feedback).

## Acknowledgements

- **[The Boring Notch](https://github.com/TheBoredTeam/boring.notch)** — for the notch window
physics.
- **[InsightFace](https://github.com/deepinsight/insightface)** — the ArcFace model doing the
recognition.
- **[Alcove](https://tryalcove.com)** — big design inspiration.


## License

[MIT](LICENSE) © Jonathan Zhou


</details>
