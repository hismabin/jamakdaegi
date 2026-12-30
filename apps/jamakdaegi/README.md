# 자막대기

번역이 도착할 때까지 영상이 기다려 주는 아이폰 앱. 이용료, 서버, API 키, 사용량 제한이 없다.

## 되는 것

| 볼 영상 | 방식 | 싱크 |
|---|---|---|
| 폰에 저장된 영상 | 앱에서 열고, 작은 창(PIP)으로도 본다 | 재생보다 앞서 자막을 만들고, 준비가 안 된 곳에서는 영상이 멈춰 기다린다 |
| 유튜브, 웹사이트 | 자막대기 안의 브라우저로 연다 | 페이지가 미리 받아 둔 소리나 유튜브 자막을 먼저 읽어 옮기고, 덜 됐으면 영상을 세워 둔다 |
| 홍궈돤쥐 같은 다른 앱 | 자막만 든 PIP창을 띄운다. 말이 끝나면 AI가 정리한 자막을 한 번만 띄운다. 6초 넘게 늦은 번역은 띄우지 않는다 | 처음 보는 영상은 소리를 들은 뒤에 옮기므로 조금 늦다 |

- 자막 가로, 세로, 글자 크기를 따로 바꾼다.
- 자막은 검은 창에 흰 글씨다. 저장된 영상에서는 영상 위와 아래 중 자리를 고른다.
- 번역은 폰 안에서 도는 번역 AI(Gemma 4 E2B)가 앞뒤 대사를 함께 읽고 의역한다. 없거나 막히면 아이폰 내장 AI → 아이폰 기본 번역 차례로 넘어가고, 누가 옮겼는지 화면에 적는다.
- 혼자 말하는 영상은 존댓말, 대화 장면은 관계에 맞춰 옮긴다. 말투는 스스로 고르거나 첫 화면에서 정한다.
- 구글 무료 모델(선택): 사용자가 자기 무료 키를 넣으면 `gemini-3.1-flash-lite`가 먼저 번역한다. 받아쓴 대사 글만 구글로 간다. 하루 사용량이 차거나 붐비면 폰 안 번역으로 넘어간다. 키는 아이폰 키체인에만 둔다.
- 훑기는 소리만 듣는다. 화면에 박힌 자막은 보지 않는다. 1.5배를 권한다. 중국어 녹음 20개로 재니 글자 오류가 원래 속도 9%, 1.5배 11%, 2배 15%였다(예비 받아쓰기 엔진 기준). 소리는 저장하지 않고 소리의 생김새와 대사 글만 최근 8시간분을 폰에 둔다.
- 화면에 나온 글자도 번역한다. 들은 대사는 흰색, 화면 글자는 노란색이다. 다른 앱에서는 방송 확장이 1초에 한 장씩 넘긴 화면을 폰 안에서 읽고 바로 버린다. 기본은 가로 전체 화면일 때만 읽는다.
- 돈 액수는 원화로 바꿔 쓴다. 유럽중앙은행 공시 환율을 [Frankfurter](https://frankfurter.dev)에서 받아 앱이 계산한다. 이때만 인터넷을 쓴다.
- 사람 이름은 처음 나왔을 때 정한 한글 표기를 그 영상이 끝날 때까지 쓴다.
- 영상 언어: 영어, 일본어, 중국어 → 한국어.

## 필요한 것

- iOS 18 이상 아이폰
- 번역 AI 파일 2.8GB. 첫 화면에서 와이파이로 한 번 받는다. 메모리 8GB인 아이폰(15 프로 이상)을 기준으로 골랐다.
- iOS 26 내장 받아쓰기를 못 쓰는 아이폰은 처음 한 번 와이파이로 240MB (받아쓰기 파일). 번역 언어팩은 iOS가 따로 묻는다.

## 설치

무료 Apple 계정의 서명은 7일이면 끝난다. 이것을 없애는 무료 방법은 없고, 만료 전에 자동으로 갱신하면 앱과 설정을 그대로 두고 계속 쓸 수 있다.
설치 파일은 GitHub 저장소의 Actions → "자막대기 아이폰 앱" → 맨 위 성공한 실행 → Artifacts의 `jamakdaegi`(압축을 풀면 `Jamakdaegi.ipa`).

| 아이폰 | 방법 | PC |
|---|---|---|
| iOS 27 이상 | [siboot](https://github.com/FrizzleM/siboot/blob/main/ashell/README.md) (a-Shell mini + WireGuard) | 필요 없음 |
| iOS 17.4~26 | PC에서 페어링 파일을 만든 뒤 같은 방법 | 처음 한 번 |

- 갱신: 단축어 앱에서 매일 `Set VPN(Loopback 연결)` → `Execute Long Command: siboot refresh`. 와이파이가 필요하다.
- 확장(App Extensions)을 빼지 않는다. 빼면 '다른 앱 자막'이 되지 않는다.
- siboot는 Apple이 만든 도구가 아니고, 제작자도 아이폰에서의 전체 과정을 시험하지 않았다고 적어 두었다(2026년 12월). 설치는 아이폰 15 프로(iOS 27.2.1)에서 됐고, 자동 갱신은 아직 확인하지 못했다.
- 유료(1년 99달러)로 등록하면 서명이 1년 가고, TestFlight 앱으로 아이폰에서 바로 깔 수 있다.

## 고치기

푸시하면 GitHub의 맥이 빌드, 시험, 화면 캡처, ipa 만들기까지 한다(`.github/workflows/jamakdaegi-ios.yml`). 공개 저장소라 무료다.
맥이 있으면 `./fetch-engine.sh && xcodegen generate` 뒤 Xcode로 연다.

| 파일 | 하는 일 |
|---|---|
| `App/PlayerModel.swift` | 영상을 세우고 다시 트는 싱크 규칙 |
| `App/FilePipeline.swift` | 재생보다 앞서 소리를 읽어 자막 만들기 |
| `App/AppleListener.swift`, `App/SpeechEngine.swift` | 받아쓰기(iOS 26 내장, 예비 SenseVoice) |
| `App/ScreenReader.swift` | 화면 글자 읽기 |
| `App/NameBook.swift`, `App/Money.swift` | 이름 표기 통일, 원화 환산 |
| `App/AIPrompt.swift` | AI에게 주는 번역 지시와 본보기 |
| `App/LocalWriter.swift` | 폰 안에서 번역 AI 돌리기 |
| `App/AITranslator.swift` | 번역기 사이를 넘어가는 규칙 |
| `Resources/page.js`, `App/WebModel.swift`, `App/WebAudio.swift` | 앱 안 브라우저: 미리 받은 소리·자막 읽기, 영상 세우기, 자막 심기 |
| `App/TranslationBroker.swift` | 아이폰 기본 번역기 |
| `App/Captions.swift` | 자막 그리기와 영상 합성 |
| `App/CloudWriter.swift` | 구글 무료 모델에 번역 맡기기 |
| `App/ReelDeck.swift`, `App/Reel.swift`, `App/SoundMap.swift` | 훑은 기록, 소리로 자리 찾기 |
| `App/LiveModel.swift`, `Broadcast/` | 다른 앱 소리와 화면 받기, 자막 PIP창 |

## 쓰인 것의 이용 조건

sherpa-onnx(Apache-2.0), llama.cpp(MIT), Gemma 4 E2B(Apache-2.0), ONNX Runtime(MIT), Pretendard(OFL, `Resources/Pretendard-LICENSE.txt`), SenseVoice(FunASR 모델 라이선스). 앱을 팔거나 공개하기 전에 SenseVoice의 라이선스 원문을 확인할 것.
