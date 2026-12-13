# typing-bench

1. Download `vertanen_noisy_typing_iui2023.zip` from https://zenodo.org/records/24225302 and unzip.
2. `python3 vertanen_to_taps.py <noisy_typing dir> taps.json`
3. Aere: `TEST_RUNNER_TAP_REPLAY=taps.json TEST_RUNNER_TAP_REPLAY_OUT=aere-typed.json xcodebuild test -scheme Aere -destination 'id=<udid>' -only-testing:AereKeyboardTests/TypingReplayTests/testReplaysAHexTapRecording`
4. Hex: clone anomalyco/hex at 3acd4fb, `xcodegen generate` in `ios/`, then `TEST_RUNNER_HEX_TAP_REPLAY=taps.json TEST_RUNNER_HEX_REPLAY_OUT=hex-typed.json xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile ... -only-testing:HEXMobileTests/TypingReplayTests/testReplaysRecordedTaps`
5. Apple: on a simulator where Aere isn't an enabled keyboard, `TEST_RUNNER_APPLE_TAP_REPLAY=taps.json TEST_RUNNER_APPLE_TAP_OUT=apple-typed.json xcodebuild test ... -only-testing:AereKeyboardUITests/AppleKeyboardTapReplayUITests` (about 0.4 s per tap).
6. Score: copy `../hex-head-to-head/score.py`, add `apple-typed.json` to its file list, run it in the folder with the three outputs.
7. Swipes: `python3 <hex>/ios/scripts/eval-futo-swipes.py fetch --split test --limit 5000`, then Hex's `SwipeHumanEvalTests/testFutoRealHumanSwipeCorpusEvaluation` (`HEX_FUTO_SWIPE_PATH`) and Aere's `SwipeReplayTests/testFutoRealHumanSwipes` (`FUTO_SWIPE_PATH`).
