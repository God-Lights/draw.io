# 프레임 작화대

애플펜슬로 한 프레임씩 그려 애니메이션을 만드는 iPad 앱입니다.

- `main`에 올리면 GitHub Actions가 서명 없는 IPA를 만듭니다. Actions 실행 화면의 `FrameAnim-unsigned-ipa`에서 받습니다.
- 서명이 없으므로 Sideloadly, AltStore 같은 도구로 서명해 설치합니다. iPadOS 16.4 이상.
- 작품은 파일 앱의 `나의 iPad > 프레임 작화대 > 작품`에 자동 저장되고, 내보낸 파일은 `내보내기`에 들어갑니다.
- SwiftUI와 UIKit으로 만든 네이티브 앱입니다. `Sources/Engine.swift`가 그리기 엔진, `CanvasView.swift`가 펜슬 입력, `project.yml`이 Xcode 프로젝트 설정(XcodeGen)입니다.
