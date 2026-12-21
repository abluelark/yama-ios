#!/bin/zsh
# Runs the UI tests against the fake Subsonic server on port 4848.
#   Tools/ui-test.sh [simulator name]
set -euo pipefail
cd "${0:A:h}/.."
[[ -d Tools/fake-subsonic/media ]] || Tools/fake-subsonic/make-media.sh
python3 -I Tools/fake-subsonic/server.py 4848 2>/dev/null &
server=$!
trap 'kill $server' EXIT
until curl -s -m 1 localhost:4848/rest/ping >/dev/null; do sleep 0.2; done
xcodegen --quiet
TEST_RUNNER_YAMA_TEST_SERVER=http://127.0.0.1:4848 xcodebuild -project Yama.xcodeproj -scheme Yama \
  -destination "platform=iOS Simulator,name=${1:-iPhone 18 Pro}" test -only-testing:YamaUITests
